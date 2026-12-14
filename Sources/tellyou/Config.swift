import Foundation

struct Config: Decodable {
    let anthropicApiKey: String
    let inworldApiKey: String
    let voiceId: String
    /// When set, answers come from Refuseless (OpenAI-compatible) instead of Claude.
    let refuselessApiKey: String?
    /// The words being spoken, shown at the bottom of the screen. On unless set to false.
    let captions: Bool?
    /// The Inworld voice of the "Кубик в Кубе" style. A deep stock voice unless set.
    let gopnikVoiceId: String?
    /// Composio project key: the user's apps (mail, calendar, tasks) for the companion.
    let composioApiKey: String?

    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tellyou/config.json")

    static func load() throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(contentsOf: fileURL))
    }
}

/// What the user asked the companion to keep in mind from one session to the next: one line
/// each, in a file they can read and edit.
enum Memory {
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tellyou/memory.md")

    static var lines: [String] {
        ((try? String(contentsOf: fileURL, encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func remember(_ line: String) {
        var all = lines
        guard !all.contains("- \(line)") else { return }
        all.append("- \(line)")
        try? all.suffix(30).joined(separator: "\n").appending("\n").write(to: fileURL, atomically: true, encoding: .utf8)
        log("remembered: \(line)")
    }

    /// Takes one line out, as it is written in the file.
    static func forget(_ line: String) {
        let rest = lines.filter { $0 != line }
        try? (rest.isEmpty ? "" : rest.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        log("forgot: \(line)")
    }

    static func clear() {
        try? "".write(to: fileURL, atomically: true, encoding: .utf8)
        log("memory cleared")
    }
}

private let logURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/tellyou.log")

func log(_ message: String) {
    let line = "\(Date().formatted(date: .omitted, time: .standard)) \(message)\n"
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: logURL)
    }
}
