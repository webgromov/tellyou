import AppKit

/// What the companion does to the Mac without touching the screen: opens apps, files and
/// links, takes pictures of the screen.
enum Mac {
    /// Whether a step is one of these, and not a click or a key.
    static func does(_ step: String) -> Bool {
        step.hasPrefix("open:") || step.hasPrefix("url:") || step.hasPrefix("shot:") || step.hasPrefix("quit:")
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
