import SwiftUI

/// A bigger piece of work the companion does on its own, in the background: it reads the
/// web and the user's apps until the goal is met, and comes back with the result.
@MainActor
final class Job: ObservableObject, Identifiable {
    enum State { case working, yourTurn, done, failed, stopped }
    let id = UUID()
    let name: String
    let goal: String
    @Published var state = State.working
    /// What it is doing right now, or what it needs, in a line.
    @Published var step = t("Starting…")
    @Published var result = ""
    /// The page where the user does their part, when the job handed a step back.
    @Published var link: URL?
    let started = Date()
    /// The whole conversation of the job: a follow-up goes on from here.
    var messages: [[String: Any]] = []
    var runner: Task<Void, Never>?

    init(name: String, goal: String) {
        self.name = name
        self.goal = goal
    }
}

@MainActor
final class JobCenter: ObservableObject {
    static let shared = JobCenter()
    @Published var jobs: [Job] = []
    var apiKey: String { LLM.current.isClaude ? LLM.current.key : "" }
    var composio: Composio?
    /// A job came back: done, failed, or waiting for the user.
    var onReturn: (Job) -> Void = { _ in }

    var isWorking: Bool { jobs.contains { $0.state == .working } }
    var needsUser: Bool { jobs.contains { $0.state == .yourTurn } }

    /// Starts a job, or tells a job with that name what else to do.
    func hand(name: String, task: String) {
        if let job = jobs.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            job.runner?.cancel()
            job.messages.append(["role": "user", "content": task])
            run(job)
            return
        }
        let job = Job(name: name, goal: task)
        job.messages = [["role": "user", "content": task]]
        jobs.append(job)
        Chat.shared.handedOff(job)
        log("job \(name): \(task)")
        run(job)
    }

    func stop(_ job: Job) {
        job.runner?.cancel()
        job.state = .stopped
        job.step = t("Stopped")
    }

    /// Goes on after a pause: the user did their part, or said to continue.
    func keepGoing(_ job: Job) {
        job.link = nil
        if job.messages.last?["role"] as? String == "assistant" {
            job.messages.append(["role": "user", "content": "Done on my side, keep going until the goal is met."])
        }
        run(job)
    }

    /// The jobs in a few lines, for the companion to answer "how is it going".
    var report: String? {
        guard !jobs.isEmpty else { return nil }
        return jobs.suffix(6).map { job in
            let state: String
            switch job.state {
            case .working: state = "working: \(job.step)"
            case .yourTurn: state = "waiting for the user: \(job.step)"
            case .done: state = "done: \(job.result.prefix(600))"
            case .failed: state = "failed: \(job.step)"
            case .stopped: state = "stopped by the user"
            }
            return "- \(job.name) (goal: \(job.goal.prefix(200))) - \(state)"
        }.joined(separator: "\n")
    }

    private func run(_ job: Job) {
        job.state = .working
        job.runner = Task {
            do {
                // Sixty rounds of tools is a long job; past that it asks before going on.
                for _ in 0..<60 {
                    let reply = try await send(job)
                    try Task.checkCancellation()
                    let content = reply["content"] as? [[String: Any]] ?? []
                    job.messages.append(["role": "assistant", "content": content])
                    let said = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                    if let note = said.last?.split(whereSeparator: \.isNewline).first.map(String.init), !note.isEmpty {
                        job.step = String(note.prefix(120))
                    }
                    switch reply["stop_reason"] as? String {
                    case "pause_turn":
                        // A web lookup is still running on the server: asked again as it stands.
                        continue
                    case "tool_use":
                        var results: [[String: Any]] = []
                        for block in content where block["type"] as? String == "tool_use" {
                            let name = block["name"] as? String ?? ""
                            let result = await Tools.execute(name, block["input"] as? [String: Any] ?? [:], composio: composio, shell: false)
                            log("job \(job.name): \(name) \(result.failed ? "failed" : "done"), \(result.text.count) characters")
                            results.append([
                                "type": "tool_result", "tool_use_id": block["id"] as? String ?? "",
                                "content": result.text, "is_error": result.failed,
                            ])
                        }
                        try Task.checkCancellation()
                        job.messages.append(["role": "user", "content": results])
                    default:
                        // The answer is what stands after the last tool: before it are progress notes.
                        let lastTool = content.lastIndex { !["text", "thinking", "redacted_thinking"].contains($0["type"] as? String ?? "") }
                        let closing = content[(lastTool.map { $0 + 1 } ?? 0)...].compactMap { $0["text"] as? String }
                        finish(job, (closing.isEmpty ? said : closing).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
                        return
                    }
                }
                job.state = .yourTurn
                job.step = t("This is taking a while. Keep going?")
                onReturn(job)
            } catch is CancellationError {
            } catch {
                log("job \(job.name) failed: \(error.localizedDescription)")
                job.state = .failed
                job.step = error.localizedDescription
                onReturn(job)
            }
        }
    }

    private func finish(_ job: Job, _ text: String) {
        // [TURN:link|what to do] hands a step back to the user.
        if let turn = text.firstMatch(of: #/\[TURN:([^|\]]*)\|([^\]]*)\]/#) {
            job.state = .yourTurn
            job.link = URL(string: String(turn.1).trimmingCharacters(in: .whitespaces)).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
            job.step = String(turn.2).trimmingCharacters(in: .whitespaces)
            job.result = text.replacing(#/\[TURN:[^\]]*\]/#, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            job.state = .done
            job.step = t("Done")
            job.result = text
        }
        log("job \(job.name) \(job.state == .done ? "done" : "hands a step back"): \(text.prefix(300))")
        onReturn(job)
    }

    private func send(_ job: Job) async throws -> [String: Any] {
        // Another model does the same job with the tools the app runs for it.
        if !LLM.current.isClaude {
            return try await LLM.current.reply(
                system: Self.prompt + ClaudeClient.remembered, history: job.messages,
                tools: await Tools.all(composio: composio, shell: false))
        }
        let connections = Connections.all.filter(\.isOn)
        var tools: [[String: Any]] = [
            ["type": "web_search_20260318", "name": "web_search", "max_uses": 25],
            ["type": "web_fetch_20260318", "name": "web_fetch", "max_uses": 15],
        ]
        tools += composio?.tools ?? []
        tools += connections.map { ["type": "mcp_toolset", "mcp_server_name": Connections.identifier(for: $0.name)] }
        var body: [String: Any] = [
            "model": "claude-opus-5-5",
            "max_tokens": 16000,
            "output_config": ["effort": "medium"],
            "thinking": ["type": "adaptive"],
            "tools": tools,
            "fallbacks": "default",
            // The job's own history is read from the cache on every round.
            "cache_control": ["type": "ephemeral"],
            "system": Self.prompt + ClaudeClient.remembered,
            "messages": job.messages,
        ]
        if !connections.isEmpty {
            body["mcp_servers"] = connections.map { connection in
                var server = ["type": "url", "url": connection.url, "name": Connections.identifier(for: connection.name)]
                if let token = connection.token, !token.isEmpty { server["authorization_token"] = token }
                return server
            }
        }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 900
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(
            connections.isEmpty ? "server-side-fallback-2026-07-01" : "server-side-fallback-2026-07-01,mcp-client-2025-11-20",
            forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(200), as: UTF8.self)
            throw NSError(domain: "tellyou", code: 8, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return json
    }

    static let prompt = """
    You are the background worker of tellyou, a companion that lives on the user's Mac. The \
    companion handed you a job. Work on it on your own until the goal is met, with the tools \
    you have: the web and the apps the user connected (mail, calendar, files, tasks and so \
    on). You do not see the screen and you do not click.

    Keep going until it is done. Do not stop to ask whether to continue, and do not wrap up \
    with work left over: a job over two weeks of mail covers all two weeks. Before each tool \
    call write one short line, in the user's language, saying what you are doing right now - \
    the user sees it as progress.

    Read and search freely. To read a document or a file from Drive, download or export it \
    as text/plain: its text comes back in the result as `content`. Do not send, publish, delete, pay or change what other people \
    see unless the job itself says so in plain words. An app can have several accounts with \
    labels: use the one the job names; when it names none, read from all of them and say \
    which account each result came from, and act on a thing in the account it lives in.

    When the job cannot go on without the user (they must sign in to an app, approve \
    something, pay, pick between options), stop and end your reply with \
    [TURN:https://the page|what the user has to do], or [TURN:|what the user has to do] when \
    there is no page. For an app that is not connected, get its sign-in link from the \
    connection tool and hand it back this way.

    The final reply, in the user's language: its first line is the gist in one sentence that \
    can be said aloud; after it the details as plain short text - no markdown tables, no ids.
    """
}
