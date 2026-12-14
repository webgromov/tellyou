import Foundation

/// Which model answers: Claude, a hosted model behind an OpenAI-style API, or one running on
/// this Mac. Chosen in the settings and kept in the config file next to the keys.
struct LLM: Equatable {
    struct Provider: Identifiable, Equatable {
        let id: String
        let title: String
        /// The root of its OpenAI-style API; empty for Claude, which has its own.
        let base: String
        var needsKey = true
        var isLocal = false
        /// Where a key is made, shown beside the field.
        var keysPage = ""
    }

    static let providers: [Provider] = [
        Provider(id: "anthropic", title: "Claude", base: "", keysPage: "console.anthropic.com"),
        Provider(id: "openai", title: "OpenAI", base: "https://api.openai.com/v1", keysPage: "platform.openai.com"),
        Provider(id: "gemini", title: "Gemini", base: "https://generativelanguage.googleapis.com/v1beta/openai", keysPage: "aistudio.google.com"),
        Provider(id: "openrouter", title: "OpenRouter", base: "https://openrouter.ai/api/v1", keysPage: "openrouter.ai"),
        Provider(id: "xai", title: "xAI", base: "https://api.x.ai/v1", keysPage: "console.x.ai"),
        Provider(id: "groq", title: "Groq", base: "https://api.groq.com/openai/v1", keysPage: "console.groq.com"),
        Provider(id: "mistral", title: "Mistral", base: "https://api.mistral.ai/v1", keysPage: "console.mistral.ai"),
        Provider(id: "deepseek", title: "DeepSeek", base: "https://api.deepseek.com/v1", keysPage: "platform.deepseek.com"),
        Provider(id: "ollama", title: "Ollama", base: "http://localhost:11434/v1", needsKey: false, isLocal: true),
        Provider(id: "lmstudio", title: "LM Studio", base: "http://localhost:1234/v1", needsKey: false, isLocal: true),
        Provider(id: "custom", title: t("Custom address"), base: "", needsKey: false),
    ]

    var provider = "anthropic"
    var key = ""
    var model = ""
    /// The API root for "custom"; the provider's own otherwise.
    var base = ""

    var isClaude: Bool { provider == "anthropic" }
    var isLocal: Bool { Self.providers.first { $0.id == provider }?.isLocal ?? false }
    var title: String { Self.providers.first { $0.id == provider }?.title ?? provider }
    var root: String {
        let own = Self.providers.first { $0.id == provider }?.base ?? ""
        return (own.isEmpty ? base : own).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    /// The one in use. Read on every request, so a change in the settings takes effect at once.
    nonisolated(unsafe) static var current = test ?? load()

    /// Test hook: TELLYOU_LLM="address|model" answers through that OpenAI-style address, the config file untouched.
    private static var test: LLM? {
        guard let parts = ProcessInfo.processInfo.environment["TELLYOU_LLM"]?.split(separator: "|"), parts.count == 2 else { return nil }
        return LLM(provider: "custom", key: "", model: String(parts[1]), base: String(parts[0]))
    }

    // MARK: - The config file

    private static var file: [String: Any] { Config.all }

    /// The quick model for watching what the user does: Haiku with Claude, the main one otherwise.
    static var fastModel: String {
        let own = Config.string("fastModel")
        return own.isEmpty ? (current.isClaude ? "claude-haiku-5-5" : current.model) : own
    }
    /// How much the model thinks before it answers: low, medium or high. Claude only.
    static var effort: String {
        let own = Config.string("effort")
        return ["low", "medium", "high"].contains(own) ? own : "low"
    }

    static func key(for provider: String) -> String {
        let file = file
        if provider == "anthropic", let key = file["anthropicApiKey"] as? String { return key }
        return (file["keys"] as? [String: String])?[provider] ?? ""
    }

    static func load() -> LLM {
        let file = file
        let provider = file["provider"] as? String ?? "anthropic"
        return LLM(provider: provider, key: key(for: provider), model: file["model"] as? String ?? "",
                   base: file["baseURL"] as? String ?? "")
    }

    /// Writes the choice and its key into the config, leaving the rest of the file as it is.
    static func save(_ llm: LLM) throws {
        try Config.update { file in
            file["provider"] = llm.provider
            file["model"] = llm.model
            file["baseURL"] = llm.base
            if llm.provider == "anthropic" {
                file["anthropicApiKey"] = llm.key
            } else {
                var keys = file["keys"] as? [String: String] ?? [:]
                keys[llm.provider] = llm.key
                file["keys"] = keys
            }
        }
        current = llm
        log("model: \(llm.title) \(llm.model)")
    }

    // MARK: - Requests

    func request(_ path: String, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: root + path) else {
            throw NSError(domain: "tellyou", code: 20, userInfo: [NSLocalizedDescriptionKey: t("The model address is not set")])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The request for a streamed chat reply, for `ClaudeClient.stream`.
    func chat(messages: [[String: Any]]) throws -> URLRequest {
        var request = try request("/chat/completions", timeout: 120)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true, "messages": messages])
        return request
    }

    /// One question with a picture, answered whole: for the observer and for finding marks.
    func ask(system: String? = nil, jpeg: Data, text: String, timeout: TimeInterval, model: String? = nil) async throws -> String {
        var messages: [[String: Any]] = []
        if let system { messages.append(["role": "system", "content": system]) }
        messages.append(["role": "user", "content": [
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())"]],
            ["type": "text", "text": text],
        ]])
        var request = try request("/chat/completions", timeout: timeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model ?? self.model, "messages": messages])
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = json?["error"] { log("model error: \(String(describing: error).prefix(200))") }
        let message = (json?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        return message?["content"] as? String ?? ""
    }

    /// The models this key or this Mac can run, by name.
    func models() async throws -> [String] {
        if isClaude { return ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"] }
        let (data, response) = try await URLSession.shared.data(for: try request("/models", timeout: 15))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let said = ((json?["error"] as? [String: Any])?["message"] as? String) ?? t("response %@", String((response as? HTTPURLResponse)?.statusCode ?? 0))
            throw NSError(domain: "tellyou", code: 21, userInfo: [NSLocalizedDescriptionKey: said])
        }
        return (json?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }.sorted()
    }
}

/// Models on this Mac through Ollama: whether it runs, and bringing a model down by name.
enum Ollama {
    static let root = "http://localhost:11434"

    static func isRunning() async -> Bool {
        var request = URLRequest(url: URL(string: root + "/api/version")!)
        request.timeoutInterval = 2
        return ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode == 200
    }

    /// Downloads a model, reporting how far it is: a share of the whole, and what it is doing.
    static func pull(_ name: String, progress: @escaping @MainActor (Double?, String) -> Void) async throws {
        var request = URLRequest(url: URL(string: root + "/api/pull")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 3600
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        let (bytes, _) = try await URLSession.shared.bytes(for: request)
        for try await line in bytes.lines {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let error = json["error"] as? String {
                throw NSError(domain: "tellyou", code: 22, userInfo: [NSLocalizedDescriptionKey: error])
            }
            let total = json["total"] as? Double, done = json["completed"] as? Double
            await progress(total.flatMap { total in done.map { $0 / max(total, 1) } }, json["status"] as? String ?? "")
        }
    }
}
