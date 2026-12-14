import Foundation

/// Everything the user can set, kept in one file they can also edit by hand:
/// `~/.config/tellyou/config.json`. Read on every use, so a change takes effect at once.
enum Config {
    static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/tellyou/config.json")

    static var all: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: fileURL))) as? [String: Any] ?? [:]
    }

    static func string(_ key: String) -> String { all[key] as? String ?? "" }

    /// Changes the file, leaving what is not touched as it is, and keeps it private.
    static func update(_ change: (inout [String: Any]) -> Void) throws {
        var file = all
        change(&file)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys]).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: - How it behaves (kept with the other switches of the panel)

    /// The words being spoken, shown at the bottom of the screen.
    static var captions: Bool {
        UserDefaults.standard.object(forKey: "captions") as? Bool ?? (all["captions"] as? Bool ?? true)
    }
    /// How long after an answer a phrase needs no name, in seconds; 0 turns that off.
    static var talkSeconds: Double { UserDefaults.standard.object(forKey: "talkSeconds") as? Double ?? 120 }
    /// After how many idle minutes the name listener lets the microphone go; 0 is never.
    static var napMinutes: Double { UserDefaults.standard.object(forKey: "napMinutes") as? Double ?? 15 }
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
