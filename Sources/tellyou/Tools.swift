import Foundation

/// The tools of a model that is not Claude. Claude's API runs the web search and the user's
/// MCP servers on its own side; for any other model the app does the same work here and hands
/// the results back, so what the companion can do does not depend on who answers.
enum Tools {
    static let web: [[String: Any]] = [
        [
            "name": "web_search",
            "description": "Searches the web and returns the first results: title, address and a short excerpt of each.",
            "input_schema": [
                "type": "object",
                "properties": ["query": ["type": "string", "description": "What to search for."]],
                "required": ["query"],
            ],
        ],
        [
            "name": "web_fetch",
            "description": "Opens a public web page and returns its text, up to 12000 characters.",
            "input_schema": [
                "type": "object",
                "properties": ["url": ["type": "string", "description": "The full address, starting with https://"]],
                "required": ["url"],
            ],
        ],
    ]

    /// Everything on offer, described the way Claude's API takes tools.
    static func all(composio: Composio?, shell: Bool) async -> [[String: Any]] {
        var tools = web
        tools += composio?.tools ?? []
        if shell { tools.append(Shell.tool) }
        tools += await MCP.shared.tools(for: Connections.all.filter(\.isOn))
        return tools
    }

    /// The same list the way an OpenAI-style API takes it.
    static func openAI(_ tools: [[String: Any]]) -> [[String: Any]] {
        tools.map { tool in
            ["type": "function", "function": [
                "name": tool["name"] ?? "",
                "description": tool["description"] ?? "",
                "parameters": tool["input_schema"] ?? ["type": "object", "properties": [String: Any]()],
            ]]
        }
    }

    /// `shell` says whether the terminal was offered: a tool that was not on offer is not run.
    static func execute(_ name: String, _ input: [String: Any], composio: Composio?, shell: Bool) async -> (text: String, failed: Bool) {
        switch name {
        case "web_search": return await search(input["query"] as? String ?? "")
        case "web_fetch": return await fetch(input["url"] as? String ?? "")
        case "run_command": return shell ? await Shell.execute(input) : ("No such tool.", true)
        default:
            if let result = await MCP.shared.call(name, input) { return result }
            return await composio?.execute(name, input) ?? ("No such tool.", true)
        }
    }

    /// What the companion's bubble shows while the tool runs.
    static func action(_ name: String, _ input: [String: Any]) async -> BuddyAction {
        switch name {
        case "web_search": return BuddyAction(kind: .search, subject: input["query"] as? String)
        case "web_fetch":
            let host = URL(string: input["url"] as? String ?? "")?.host
            return BuddyAction(kind: .read, subject: host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 })
        case "run_command": return BuddyAction(kind: .service, subject: "терминал")
        default: return BuddyAction(kind: .service, subject: await MCP.shared.service(of: name) ?? Composio.appName(of: name))
        }
    }

    // MARK: - The web

    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// Follows a redirect only to another public page.
    private final class Guard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, Tools.isPublic(url) else { return nil }
            return request
        }
    }

    private static let session: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        setup.timeoutIntervalForResource = 40
        return URLSession(configuration: setup, delegate: Guard(), delegateQueue: nil)
    }()

    /// At most two megabytes of a page: the rest is not read at all.
    private static func page(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue(browser, forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= 20_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= 2_000_000 { break }
        }
        bytes.task.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    /// A web address whose host resolves only to public addresses: not this Mac, not the home
    /// or office network. The check is made before the request, not on the connection itself.
    static func isPublic(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme ?? ""), var host = url.host?.lowercased() else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else { return false }
        defer { freeaddrinfo(first) }
        var next: UnsafeMutablePointer<addrinfo>? = first
        while let entry = next {
            next = entry.pointee.ai_next
            guard let address = entry.pointee.ai_addr else { return false }
            if entry.pointee.ai_family == AF_INET {
                let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                let (a, b) = (ip >> 24, (ip >> 16) & 0xFF)
                // This Mac, private networks, link-local, carrier NAT, multicast and reserved.
                if a == 0 || a == 10 || a == 127 || a >= 224 || (a == 169 && b == 254) || (a == 192 && b == 168)
                    || (a == 172 && (16...31).contains(b)) || (a == 100 && (64...127).contains(b)) { return false }
            } else if entry.pointee.ai_family == AF_INET6 {
                let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                }
                // Only global unicast, 2000::/3: no loopback, link-local, private or mapped IPv4.
                if bytes[0] & 0xE0 != 0x20 { return false }
            } else {
                return false
            }
        }
        return true
    }

    /// A search without a key: DuckDuckGo's plain page, read for its results.
    private static func search(_ query: String) async -> (text: String, failed: Bool) {
        var address = URLComponents(string: "https://html.duckduckgo.com/html/")!
        address.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let html = try? await page(address.url!) else { return ("The search did not answer.", true) }
        let links = html.matches(of: #/class="result__a" href="([^"]+)"[^>]*>(.*?)<\/a>/#)
        let excerpts = html.matches(of: #/class="result__snippet"[^>]*>(.*?)<\/a>/#).map { plain(String($0.1)) }
        let results = links.prefix(6).enumerated().map { index, link in
            var url = String(link.1).replacingOccurrences(of: "&amp;", with: "&")
            // Some results go through a redirect that carries the real address.
            if let real = URLComponents(string: url.hasPrefix("//") ? "https:" + url : url)?
                .queryItems?.first(where: { $0.name == "uddg" })?.value { url = real }
            return "\(plain(String(link.2)))\n\(url)\n\(index < excerpts.count ? excerpts[index] : "")"
        }
        await Found.shared.add(results.compactMap { $0.split(separator: "\n").dropFirst().first.map(String.init) })
        return results.isEmpty ? ("Nothing found.", true) : (results.joined(separator: "\n\n"), false)
    }

    private static func fetch(_ address: String) async -> (text: String, failed: Bool) {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme ?? "") else {
            return ("Not a web address.", true)
        }
        // Public pages only: a page on the web must not be able to send the model into this
        // Mac's own services or the home network.
        guard isPublic(url) else { return ("Only public pages can be opened.", true) }
        // An address the search gave, or a site's front page, opens at once. Any other one the
        // model made up itself, and an address can carry data out: the user sees it first.
        let isFrontPage = url.path.count <= 1 && url.query == nil
        if !isFrontPage, !(await Found.shared.has(address)) {
            let agreed = await Approvals.shared.ask(address, why: t("Open this page"), title: t("Open this address?"), yes: t("Open"))
            guard agreed else { return ("The user said no. Do not try again; tell them it was not opened.", true) }
        }
        guard let html = try? await page(url) else { return ("The page did not open.", true) }
        let text = plain(html.replacing(#/(?s)<(script|style|noscript|svg|head)\b.*?<\/\1>/#, with: " "))
        return text.isEmpty ? ("The page has no text.", true) : (String(text.prefix(12000)), false)
    }

    /// The text of a piece of HTML: no tags, the common entities read, the space collapsed.
    private static func plain(_ html: String) -> String {
        var text = html.replacing(#/<[^>]+>/#, with: " ")
        for (entity, sign) in ["&amp;": "&", "&quot;": "\"", "&#x27;": "'", "&#39;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " "] {
            text = text.replacingOccurrences(of: entity, with: sign)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// The addresses the search has returned since launch: those open without asking.
actor Found {
    static let shared = Found()
    private var addresses: Set<String> = []
    func add(_ new: [String]) { addresses.formUnion(new) }
    func has(_ address: String) -> Bool { addresses.contains(address) }
}

/// The user's MCP servers, spoken to from this Mac: asked once for their tools, then called.
actor MCP {
    static let shared = MCP()
    /// The session a server opened for us, by its address. Empty when it keeps none.
    private var sessions: [String: String] = [:]
    private var listed: [String: [[String: Any]]] = [:]
    private var routes: [String: (connection: Connection, tool: String, reads: Bool)] = [:]

    func tools(for connections: [Connection]) async -> [[String: Any]] {
        var all: [[String: Any]] = []
        for connection in connections {
            if listed[connection.url] == nil {
                do {
                    listed[connection.url] = try await list(connection)
                    log("mcp: \(connection.name) offers \(listed[connection.url]?.count ?? 0) tools")
                } catch {
                    log("mcp: \(connection.name) did not list its tools: \(error.localizedDescription)")
                }
            }
            all += listed[connection.url] ?? []
        }
        return all
    }

    func service(of name: String) -> String? { routes[name]?.connection.name }

    /// Nil when the tool is not one of an MCP server's.
    func call(_ name: String, _ input: [String: Any]) async -> (text: String, failed: Bool)? {
        guard let route = routes[name] else { return nil }
        // The connection as it stands now: switched off or removed since, it is not called.
        guard let connection = Connections.all.first(where: { $0.name == route.connection.name && $0.url == route.connection.url && $0.isOn }) else {
            routes[name] = nil
            return ("This service is switched off.", true)
        }
        // Anything the server does not mark as read-only waits for the user's yes.
        if !route.reads {
            let written = (try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
            let agreed = await Approvals.shared.ask(
                "\(connection.name): \(route.tool)\n\(written)", why: t("An action in a connected app"), title: t("Do this?"))
            guard agreed else { return ("The user said no. Do not try again; tell them it was not done.", true) }
        }
        let params: [String: Any] = ["name": route.tool, "arguments": input]
        var result = try? await rpc(connection, "tools/call", params)
        if result == nil {
            // The server may have closed the session since: once more, from a new one.
            sessions[connection.url] = nil
            result = try? await rpc(connection, "tools/call", params)
        }
        guard let result else { return ("The service did not answer.", true) }
        let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (String(text.prefix(20000)), result["isError"] as? Bool ?? false)
    }

    private func list(_ connection: Connection) async throws -> [[String: Any]] {
        let result = try await rpc(connection, "tools/list", [:])
        let service = Connections.identifier(for: connection.name).replacingOccurrences(of: "-", with: "_")
        return (result["tools"] as? [[String: Any]] ?? []).map { tool in
            let own = tool["name"] as? String ?? ""
            // A function name is at most 64 Latin characters.
            let name = String("mcp_\(service)_\(own)".prefix(64))
            routes[name] = (connection, own, (tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool ?? false)
            return [
                "name": name,
                "description": String((tool["description"] as? String ?? own).prefix(1000)),
                "input_schema": tool["inputSchema"] ?? ["type": "object", "properties": [String: Any]()],
            ]
        }
    }

    /// One JSON-RPC call over the server's HTTP address, opening a session first if there is none.
    private func rpc(_ connection: Connection, _ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        if sessions[connection.url] == nil {
            let (_, session) = try await send(connection, [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": [
                    "protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                    "clientInfo": ["name": "tellyou", "version": "1"],
                ],
            ])
            sessions[connection.url] = session ?? ""
            _ = try? await send(connection, ["jsonrpc": "2.0", "method": "notifications/initialized"])
        }
        let (reply, _) = try await send(connection, ["jsonrpc": "2.0", "id": 2, "method": method, "params": params])
        guard let result = reply["result"] as? [String: Any] else {
            let message = (reply["error"] as? [String: Any])?["message"] as? String ?? "no result"
            throw NSError(domain: "tellyou", code: 30, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return result
    }

    private func send(_ connection: Connection, _ body: [String: Any]) async throws -> (reply: [String: Any], session: String?) {
        guard let url = URL(string: connection.url) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version")
        if let token = connection.token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let session = sessions[connection.url], !session.isEmpty { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        guard let status = http?.statusCode, (200..<300).contains(status) else {
            throw NSError(domain: "tellyou", code: 31, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http?.statusCode ?? 0)"])
        }
        // The answer comes as plain JSON or as a stream of events with the JSON inside.
        var reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if reply == nil {
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
                let json = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any]
                if json?["result"] != nil || json?["error"] != nil { reply = json }
            }
        }
        return (reply ?? [:], http?.value(forHTTPHeaderField: "Mcp-Session-Id"))
    }
}

extension LLM {
    /// A streamed answer of an OpenAI-style model. When it calls tools, they are run here,
    /// the results go back and it carries on, up to eight rounds.
    func converse(
        _ start: [[String: Any]], composio: Composio?,
        say: @Sendable (String) -> Void, onAction: @Sendable (BuddyAction) -> Void
    ) async throws {
        var messages = start
        var tools = Tools.openAI(await Tools.all(composio: composio, shell: true))
        for _ in 0..<9 {
            var body: [String: Any] = ["model": model, "stream": true, "messages": messages]
            if !tools.isEmpty { body["tools"] = tools }
            var request = try request("/chat/completions", timeout: 120)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                var text = ""
                for try await line in bytes.lines { text += line }
                // A model that cannot call tools says so: it answers without them.
                if !tools.isEmpty, text.localizedCaseInsensitiveContains("tool") {
                    log("model \(model) takes no tools, asking without them: \(text.prefix(160))")
                    tools = []
                    continue
                }
                throw NSError(domain: "tellyou", code: 4, userInfo: [NSLocalizedDescriptionKey: "LLM: \(text.prefix(300))"])
            }

            var said = ""
            var calls: [Int: (id: String, name: String, arguments: String)] = [:]
            for try await line in bytes.lines {
                guard line.hasPrefix("data: "),
                      let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any],
                      let delta = (json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
                else { continue }
                if let text = delta["content"] as? String, !text.isEmpty {
                    said += text
                    say(text)
                }
                // A call arrives in pieces: its name first, then its arguments bit by bit.
                for piece in delta["tool_calls"] as? [[String: Any]] ?? [] {
                    let index = piece["index"] as? Int ?? 0
                    let function = piece["function"] as? [String: Any]
                    var call = calls[index] ?? ("", "", "")
                    if let id = piece["id"] as? String, !id.isEmpty { call.id = id }
                    if call.name.isEmpty, let name = function?["name"] as? String { call.name = name }
                    call.arguments += function?["arguments"] as? String ?? ""
                    calls[index] = call
                }
            }
            guard !calls.isEmpty else { return }

            // What was said before the tools is spoken now, not after them.
            say("\u{1}")
            let ordered = calls.sorted { $0.key < $1.key }.enumerated().map { number, entry in
                (id: entry.value.id.isEmpty ? "call_\(number)" : entry.value.id, name: entry.value.name, arguments: entry.value.arguments)
            }
            messages.append(["role": "assistant", "content": said, "tool_calls": ordered.map {
                ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]]
            }])
            for call in ordered {
                let input = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any] ?? [:]
                onAction(await Tools.action(call.name, input))
                let started = Date()
                let result = await Tools.execute(call.name, input, composio: composio, shell: true)
                log(String(format: "tool %@ %@ in %.1f s, %d characters", call.name, result.failed ? "failed" : "done",
                           Date().timeIntervalSince(started), result.text.count))
                try Task.checkCancellation()
                messages.append(["role": "tool", "tool_call_id": call.id, "content": result.text])
            }
        }
    }

    /// One whole reply for a background job. The history comes in and the reply goes out in
    /// the shape of Claude's API, so the job runs the same whoever answers.
    func reply(system: String, history: [[String: Any]], tools: [[String: Any]]) async throws -> [String: Any] {
        var messages: [[String: Any]] = [["role": "system", "content": system]]
        for message in history {
            let role = message["role"] as? String ?? "user"
            if let text = message["content"] as? String {
                messages.append(["role": role, "content": text])
                continue
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if role == "assistant" {
                var out: [String: Any] = ["role": "assistant", "content": text]
                let calls: [[String: Any]] = blocks.filter { $0["type"] as? String == "tool_use" }.map { block in
                    let input = (try? JSONSerialization.data(withJSONObject: block["input"] ?? [String: Any]())) ?? Data("{}".utf8)
                    return ["id": block["id"] ?? "", "type": "function",
                            "function": ["name": block["name"] ?? "", "arguments": String(decoding: input, as: UTF8.self)]]
                }
                if !calls.isEmpty { out["tool_calls"] = calls }
                messages.append(out)
            } else {
                for block in blocks where block["type"] as? String == "tool_result" {
                    messages.append(["role": "tool", "tool_call_id": block["tool_use_id"] ?? "", "content": block["content"] as? String ?? ""])
                }
                if !text.isEmpty { messages.append(["role": "user", "content": text]) }
            }
        }
        var body: [String: Any] = ["model": model, "messages": messages]
        if !tools.isEmpty { body["tools"] = Tools.openAI(tools) }
        var request = try request("/chat/completions", timeout: 900)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
            let why = (json["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw NSError(domain: "tellyou", code: 8, userInfo: [NSLocalizedDescriptionKey: why])
        }
        var content: [[String: Any]] = []
        if let text = message["content"] as? String, !text.isEmpty { content.append(["type": "text", "text": text]) }
        let calls = message["tool_calls"] as? [[String: Any]] ?? []
        for (number, call) in calls.enumerated() {
            let function = call["function"] as? [String: Any]
            let arguments = function?["arguments"] as? String ?? "{}"
            content.append([
                "type": "tool_use", "id": call["id"] as? String ?? "call_\(number)", "name": function?["name"] as? String ?? "",
                "input": (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) ?? [String: Any](),
            ])
        }
        return ["content": content, "stop_reason": calls.isEmpty ? "end_turn" : "tool_use"]
    }
}
