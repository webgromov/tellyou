import Foundation

/// Composio: the user's apps (mail, calendar, tasks, files…) behind one session. It signs in
/// to each app in the browser and keeps the tokens; the companion only calls its tools.
final class Composio: @unchecked Sendable {
    private let apiKey: String
    private let base = "https://backend.composio.dev/api/v3.1/tool_router/session"
    private var sessionId: String?
    /// The session's tools as Claude takes them: a search over all apps, running a tool,
    /// managing connections.
    private(set) var tools: [[String: Any]] = []

    init(apiKey: String) {
        self.apiKey = apiKey
    }

    /// Opens a session for this Mac's one user and reads what tools it offers.
    func prepare() async {
        do {
            let session = try await call("", body: [
                "user_id": "tellyou",
                // A work account and a personal one of the same app, side by side.
                "multi_account": ["enable": true, "max_accounts_per_toolkit": 5],
            ])
            guard let id = session["session_id"] as? String else {
                log("composio: no session in the reply: \(String(describing: session).prefix(200))")
                return
            }
            sessionId = id
            var found: [[String: Any]] = []
            var cursor = ""
            repeat {
                let page = try await call("/\(id)/tools?limit=500" + (cursor.isEmpty ? "" : "&cursor=\(cursor)"), body: nil)
                for item in page["items"] as? [[String: Any]] ?? [] {
                    // The remote shell and workbench are for bulk data jobs: not what a voice companion needs.
                    guard let slug = item["slug"] as? String, !slug.contains("REMOTE") else { continue }
                    found.append([
                        "name": slug, "description": String((item["description"] as? String ?? slug).prefix(4000)),
                        "input_schema": item["input_parameters"] as? [String: Any] ?? ["type": "object", "properties": [String: Any]()],
                    ])
                }
                cursor = page["next_cursor"] as? String ?? ""
            } while !cursor.isEmpty
            tools = found
            _ = try? await accounts()
            _ = try? await apps()
            log("composio: session ready, tools: \(found.compactMap { $0["name"] as? String }.joined(separator: ", "))")
        } catch {
            log("composio: \(error.localizedDescription)")
        }
    }

    /// Runs one tool and returns what it gave back as text for the model.
    func execute(_ slug: String, _ arguments: [String: Any]) async -> (text: String, failed: Bool) {
        guard let sessionId else { return ("Composio is not connected.", true) }
        // Sending, creating, changing and deleting in the user's apps wait for their yes.
        let changes = Self.changes(slug, arguments)
        if !changes.isEmpty {
            let shown = changes.joined(separator: "\n\n")
            let agreed = await Approvals.shared.ask(shown, why: t("An action in a connected app"), title: t("Do this?"))
            log("composio: the user \(agreed ? "allowed" : "declined"): \(changes.map { $0.prefix(60) }.joined(separator: "; "))")
            guard agreed else { return ("The user declined this action. Do not ask again; go on without it or stop.", true) }
        }
        do {
            let reply = try await call("/\(sessionId)/execute", body: ["tool_slug": slug, "arguments": arguments])
            let failed = reply["result_type"] as? String == "failed" || !(reply["error"] is NSNull || reply["error"] == nil)
            var payload: Any = failed ? (reply["error"] ?? reply) : (reply["data"] ?? reply)
            // A downloaded file comes back as a link to a temporary copy: its text is read in.
            let hadFile = String(describing: payload).contains("s3url")
            if hadFile { payload = await Self.withFiles(payload) }
            let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])) ?? Data()
            // A mailbox can come back as megabytes: the model gets the head of it.
            return (String(String(decoding: data, as: UTF8.self).prefix(hadFile ? 160_000 : 40_000)), failed)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private static let lookingWords: Set<String> = ["GET", "LIST", "FETCH", "SEARCH", "FIND", "READ", "RETRIEVE", "QUERY", "LOOKUP", "VIEW", "COUNT", "CHECK", "DOWNLOAD", "EXPORT"]
    private static let changingWords: Set<String> = [
        "SEND", "CREATE", "DELETE", "UPDATE", "REMOVE", "ADD", "POST", "REPLY", "FORWARD", "TRASH", "MOVE", "MODIFY", "PATCH", "INSERT",
        "SHARE", "INVITE", "UPLOAD", "WRITE", "SET", "EDIT", "DRAFT", "ARCHIVE", "COMPLETE", "CLOSE", "MERGE", "CANCEL", "RENAME", "COPY",
        "ACCEPT", "DECLINE", "PUBLISH", "BATCH", "EXECUTE", "RUN", "MARK", "APPEND", "CLEAR", "REVOKE", "IMPORT", "SUBSCRIBE", "UNSUBSCRIBE",
        "REPLACE", "RESET", "STOP", "START", "PAUSE", "PLAY", "RESUME", "TRANSFER", "PAY", "BUY", "ORDER", "ENABLE", "DISABLE", "APPROVE",
        "REJECT", "ASSIGN", "RESTORE", "EMPTY", "PURGE", "DESTROY", "DROP", "TRUNCATE", "SUBMIT", "GRANT", "LEAVE", "JOIN", "FOLLOW",
        "BLOCK", "PIN", "STAR", "LIKE", "REACT", "COMMENT", "SCHEDULE", "TRIGGER", "DEPLOY", "RELEASE", "CONVERT", "GENERATE", "PUT",
        "SAVE", "STORE", "SYNC", "TOGGLE", "SKIP", "SEEK", "QUEUE", "UNDO", "RESOLVE", "REOPEN", "DUPLICATE", "CLONE", "FORK", "LOCK",
        "UNLOCK", "SIGN", "DISMISS", "MUTE", "UNMUTE", "BAN", "KICK", "CALL", "DIAL", "PRINT", "REGISTER", "LOGOUT", "INSTALL",
    ]

    /// The calls in a tool use that change something in the user's apps, each as its name and
    /// arguments, to be shown to the user. A tool that is not clearly only looking counts.
    static func changes(_ slug: String, _ arguments: [String: Any]) -> [String] {
        if ["COMPOSIO_SEARCH_TOOLS", "COMPOSIO_GET_TOOL_SCHEMAS", "COMPOSIO_MANAGE_CONNECTIONS"].contains(slug) { return [] }
        var calls: [(String, Any)] = [(slug, arguments)]
        if slug == "COMPOSIO_MULTI_EXECUTE_TOOL" {
            calls = (arguments["tools"] as? [[String: Any]] ?? []).map { ($0["tool_slug"] as? String ?? "?", $0["arguments"] ?? [:]) }
            if calls.isEmpty { calls = [(slug, arguments)] }
        }
        return calls.compactMap { name, input in
            // Only looking when the verb says so, where a name carries its verb: right after the
            // app's name or at the very end, and no word of the name is one that changes things.
            let ordered = name.uppercased().split(separator: "_").map(String.init)
            let verbs = [ordered.dropFirst().first, ordered.count > 2 ? ordered.last : nil].compactMap { $0 }
            if verbs.contains(where: lookingWords.contains), Set(ordered).isDisjoint(with: changingWords) { return nil }
            let data = (try? JSONSerialization.data(withJSONObject: input, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            // Shown whole: what the user agrees to is exactly what is sent.
            return name + " " + String(decoding: data, as: UTF8.self)
        }
    }

    /// Puts the text of every downloaded file into the result in place of its link, which
    /// the model has no way to open. Files that are not text keep a note saying so.
    private static func withFiles(_ value: Any) async -> Any {
        if let list = value as? [Any] {
            var out: [Any] = []
            for item in list { out.append(await withFiles(item)) }
            return out
        }
        guard var object = value as? [String: Any] else { return value }
        if let address = object["s3url"] as? String, let url = URL(string: address), url.scheme == "https" {
            object["s3url"] = nil
            let kind = (object["mimetype"] as? String ?? "").lowercased()
            let isText = kind.hasPrefix("text/") || ["json", "csv", "xml", "markdown", "yaml"].contains { kind.contains($0) }
            if isText, let (data, _) = try? await URLSession.shared.data(from: url) {
                let text = String(decoding: data, as: UTF8.self)
                object["content"] = String(text.prefix(140_000))
                log("composio: read \(text.count) characters of \(object["name"] as? String ?? "a file")")
            } else {
                object["note"] = "This file is not text and cannot be read here. Export it again as text/plain."
            }
            return object
        }
        for (key, inner) in object where inner is [Any] || inner is [String: Any] { object[key] = await withFiles(inner) }
        return object
    }

    /// The page where the user signs in to an app, e.g. "gmail" or "googlecalendar".
    func link(toolkit: String) async throws -> URL {
        guard let sessionId else { throw problem(t("Composio has not connected yet")) }
        let reply = try await call("/\(sessionId)/link", body: ["toolkit": toolkit])
        guard let address = reply["redirect_url"] as? String, let url = URL(string: address) else {
            throw problem(t("Composio gave no sign-in link for %@", toolkit))
        }
        return url
    }

    /// An app as the panel lists it.
    struct App: Identifiable, Equatable {
        let id: String
        let name: String
        let logo: URL?
        let isConnected: Bool
    }

    /// The apps people connect first, in the order the panel shows them.
    static let popular = [
        "gmail", "googlecalendar", "googledrive", "googledocs", "googlesheets", "notion",
        "slack", "github", "linear", "todoist", "telegram", "figma",
    ]

    /// The popular apps with whether the user has signed in to each.
    func apps() async throws -> [App] {
        let found = try await list("&toolkits=" + Self.popular.joined(separator: ",")).apps
        knownApps = Self.popular.compactMap { slug in found.first { $0.id == slug } }
        return knownApps
    }

    /// An account the user signed in to: which app, as whom, under what label.
    struct Account: Identifiable, Equatable {
        let id: String
        let app: String
        /// The address it signs in as, when the app tells; otherwise Composio's own name for it.
        let address: String
        var label: String
        let since: Date?
    }

    /// What was read last, so the panel opens on it at once and not on an empty page.
    private(set) var knownAccounts: [Account] = []
    private(set) var knownApps: [App] = []

    /// Every account the user is signed in to, oldest first.
    func accounts() async throws -> [Account] {
        let reply = try await call(nil, at: Self.root + "/connected_accounts?user_ids=tellyou&statuses=ACTIVE&limit=100&order_direction=asc", body: nil)
        let dates = ISO8601DateFormatter()
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        knownAccounts = (reply["items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let app = (item["toolkit"] as? [String: Any])?["slug"] as? String else { return nil }
            let data = item["data"] as? [String: Any] ?? [:]
            let address = Self.email(in: data["id_token"] as? String) ?? data["displayName"] as? String
                ?? item["word_id"] as? String ?? id
            return Account(id: id, app: app, address: address, label: item["alias"] as? String ?? "",
                           since: (item["created_at"] as? String).flatMap(dates.date))
        }
        return knownAccounts
    }

    /// Signs the account out for good.
    func disconnect(_ account: Account) async throws {
        _ = try await call(nil, at: Self.root + "/connected_accounts/\(account.id)", method: "DELETE", body: nil)
    }

    /// "Work", "Personal": how the user tells two accounts of one app apart. Empty clears it.
    func label(_ account: Account, _ label: String) async throws {
        _ = try await call(nil, at: Self.root + "/connected_accounts/\(account.id)", method: "PATCH", body: ["alias": label])
    }

    /// Apps whose name matches what was typed.
    func search(_ words: String) async throws -> [App] {
        let query = words.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return try await list("&search=" + query).apps
    }

    /// The address inside a Google sign-in token: its middle part is plain JSON.
    private static func email(in token: String?) -> String? {
        guard let part = token?.split(separator: ".").dropFirst().first else { return nil }
        var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    /// One app by its slug, to see whether a sign-in has landed.
    func app(_ slug: String) async throws -> App? {
        try await list("&toolkits=" + slug).apps.first
    }

    /// The next stretch of the whole catalogue, most used first, without the popular ones
    /// and without tools that need no sign-in. `next` is nil at the end.
    func catalogue(after cursor: String?) async throws -> (apps: [App], next: String?) {
        try await list(cursor.map { "&cursor=\($0)" } ?? "", skipping: Set(Self.popular))
    }

    private func list(_ query: String, skipping: Set<String> = []) async throws -> (apps: [App], next: String?) {
        guard let sessionId else { throw problem(t("Composio has not connected yet")) }
        let reply = try await call("/\(sessionId)/toolkits?limit=50" + query, body: nil)
        let found = (reply["items"] as? [[String: Any]] ?? []).compactMap { item -> App? in
            guard let slug = item["slug"] as? String, !skipping.contains(slug), item["is_no_auth"] as? Bool != true else { return nil }
            let account = item["connected_account"] as? [String: Any]
            let status = (account?["status"] as? String)?.uppercased()
            return App(id: slug, name: item["name"] as? String ?? slug,
                       logo: ((item["meta"] as? [String: Any])?["logo"] as? String).flatMap(URL.init),
                       isConnected: account != nil && (status == nil || status == "ACTIVE"))
        }
        return (found, reply["next_cursor"] as? String)
    }

    /// "GMAIL_FETCH_EMAILS" -> "Gmail", for the companion's bubble.
    static func appName(of slug: String) -> String {
        let head = slug.split(separator: "_").first.map(String.init) ?? slug
        return head == "COMPOSIO" ? t("apps") : head.capitalized
    }

    private static let root = "https://backend.composio.dev/api/v3.1"

    private func call(_ path: String?, at address: String? = nil, method: String? = nil, body: [String: Any]?) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: address ?? base + (path ?? ""))!)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.timeoutInterval = 60
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let method { request.httpMethod = method }
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw problem("Composio: \(message)")
        }
        return json
    }

    private func problem(_ text: String) -> NSError {
        NSError(domain: "tellyou", code: 7, userInfo: [NSLocalizedDescriptionKey: text])
    }
}
