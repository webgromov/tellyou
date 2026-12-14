import AppKit

/// What the companion does to the Mac without touching the screen: opens apps, files and
/// links, takes pictures of the screen.
enum Mac {
    /// Whether a step is one of these, and not a click or a key.
    static func does(_ step: String) -> Bool {
        step.hasPrefix("open:") || step.hasPrefix("url:") || step.hasPrefix("shot:") || step.hasPrefix("quit:")
    }

    /// What the user is asked before the step runs, or nil when it is harmless: a link that
    /// carries data in it, or a file that is a program.
    static func question(for step: String) -> String? {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let what = parts[1]
        if parts[0] == "url" {
            // Only a site's front page opens at once: a path, a query or a long name can carry data out.
            guard let url = URLComponents(string: what), let host = url.host else { return t("Open this link?") }
            let labels = host.split(separator: ".")
            let isBare = url.query == nil && url.fragment == nil && url.user == nil && (url.path.isEmpty || url.path == "/")
                && labels.count <= 3 && labels.allSatisfy { $0.count <= 20 }
            return isBare ? nil : t("Open this link?")
        }
        guard parts[0] == "open", what.hasPrefix("/") || what.hasPrefix("~") else { return nil }
        let path = NSString(string: what).expandingTildeInPath
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
        let kind = (path as NSString).pathExtension.lowercased()
        let documents: Set<String> = ["txt", "md", "pdf", "png", "jpg", "jpeg", "gif", "heic", "webp", "mp3", "wav", "m4a", "mp4", "mov",
                                      "csv", "json", "docx", "xlsx", "pptx", "pages", "numbers", "key", "drp", "psd", "fig", "svg", "zip"]
        if isFolder.boolValue, kind.isEmpty { return nil }
        return documents.contains(kind) && !FileManager.default.isExecutableFile(atPath: path) ? nil : t("Open this file?")
    }

    /// Runs a step written as "open:Safari", "url:https://…", "shot:file" or "shot:clipboard".
    static func run(_ step: String) {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let what = parts[1]
        switch parts[0] {
        case "open":
            // A path opens as a file or folder, anything else is an app's name.
            let isPath = what.hasPrefix("/") || what.hasPrefix("~")
            launch("/usr/bin/open", isPath ? [NSString(string: what).expandingTildeInPath] : ["-a", what])
        case "quit":
            let apps = NSWorkspace.shared.runningApplications.filter { $0.localizedName?.caseInsensitiveCompare(what) == .orderedSame }
            if apps.isEmpty { log("no running app named \(what)") }
            apps.forEach { $0.terminate() }
        case "url":
            guard let url = URL(string: what), ["http", "https"].contains(url.scheme) else {
                log("not a link: \(what)")
                return
            }
            NSWorkspace.shared.open(url)
        default:
            if what == "clipboard" {
                launch("/usr/sbin/screencapture", ["-x", "-c"])
            } else {
                let name = "tellyou \(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))).png"
                let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/\(name)")
                launch("/usr/sbin/screencapture", ["-x", file.path])
            }
        }
    }

    private static func launch(_ tool: String, _ arguments: [String]) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        do { try task.run() } catch { log("\(tool) failed: \(error.localizedDescription)") }
    }
}
