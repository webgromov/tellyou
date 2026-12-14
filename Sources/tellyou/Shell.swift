import AppKit

/// Terminal commands the companion may run on the Mac, behind three gates: a command known to
/// only read runs at once, anything else waits for the user's yes, and a short list never runs.
enum Shell {
    enum Risk: Equatable { case safe, ask, never(String) }

    static let tool: [String: Any] = [
        "name": "run_command",
        "description": "Runs a zsh command on the user's Mac, in their home folder, and returns what it printed "
            + "(up to 12000 characters, 60 seconds). Read-only commands run at once; anything that changes, deletes, "
            + "installs, sends or runs code is shown to the user first and runs only if they agree; a few destructive "
            + "ones are refused outright. One command per call, no interactive programs.",
        "input_schema": [
            "type": "object",
            "properties": [
                "command": ["type": "string", "description": "The command, exactly as it should be run."],
                "why": ["type": "string", "description": "One short phrase in the user's language: what this does, shown to them when asking."],
            ],
            "required": ["command", "why"],
        ],
    ]

    /// Never run, whatever the user says to the companion: wiping disks or the home folder,
    /// root, turning protections off, reading keys and passwords, running code from the net.
    private static let never: [(String, String)] = [
        (#"(?:^|[\s;&|(])sudo(?:\s|$)"#, "runs as root"),
        (#"\brm\s+(?:-[a-z]*\s+)*(?:--no-preserve-root\s+)?["']?(?:/|~/?|\$HOME/?|/\*|~/\*|\$HOME/\*|/(?:System|Library|Applications|Users|usr|bin|sbin|etc|var|private|Volumes)/?|~/(?:Library|Documents|Desktop|Downloads|www)/?)["']?(?:\s|$|;|&|\|)"#, "deletes a whole system or home folder"),
        (#"\b(?:mkfs|newfs\w*|fdisk|gpt|asr)\b"#, "formats a disk"),
        (#"\bdiskutil\s+(?:erase\w*|partitionDisk|reformat|zeroDisk|randomDisk|secureErase|apfs\s+delete\w*)"#, "erases a disk"),
        (#"\bdd\b[^|;&]*\bof=/dev/"#, "writes over a disk"),
        (#">\s*/dev/(?:r?disk|sd)"#, "writes over a disk"),
        (#":\s*\(\s*\)\s*\{[^}]*\|[^}]*&[^}]*\}"#, "is a fork bomb"),
        (#"\b(?:shutdown|reboot|halt)\b"#, "turns the Mac off"),
        (#"\b(?:csrutil|nvram|bless)\b|\bspctl\s+--(?:master-disable|global-disable)|\bfdesetup\s+disable|\btmutil\s+(?:delete|disable)"#, "turns a system protection off"),
        (#"\bsecurity\s+(?:dump-keychain|find-(?:generic|internet)-password|delete-keychain|export|unlock-keychain)"#, "reads or removes the keychain"),
        (#"\.ssh/(?:id_|.*_(?:rsa|ed25519|ecdsa)\b)(?!\S*\.pub)|\.config/tellyou/config\.json|\.aws/credentials|\.netrc|\.gnupg/|(?:^|[\s/])\.env(?:\.\w+)?(?:\s|$)|Cookies\.binarycookies|Login Data|key4\.db"#, "reads keys or passwords"),
        (#"\b(?:curl|wget)\b[^;&]*\|\s*(?:sudo\s+)?(?:ba|z|da|k)?sh\b|\b(?:ba|z)?sh\s+<\s*\(\s*(?:curl|wget)"#, "runs code straight from the net"),
        (#"\b(?:chmod|chown)\s+(?:-[a-zA-Z]+\s+)*\S+\s+(?:/|~|\$HOME)/?(?:\s|$)"#, "changes rights on a whole system or home folder"),
        (#"\bkillall?\s+(?:-\S+\s+)*(?:WindowServer|loginwindow|launchd|kernel_task)\b|\bkill\s+(?:-\S+\s+)*-?1(?:\s|$)"#, "kills the system"),
        (#"\bgit\s+push\b[^;&|]*(?:--force(?!-with-lease)|\s-f(?:\s|$))"#, "force-pushes over a remote branch"),
        (#">\s*(?:/etc/|/System/|/usr/(?!local)|/bin/|/sbin/)|\b(?:crontab\s+-r|history\s+-c)\b"#, "changes system files"),
    ]

    /// Commands that only look: run without asking, as long as nothing is written or launched.
    private static let readers: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "less", "wc", "grep", "egrep", "fgrep", "rg", "find", "fd", "tree", "stat", "file",
        "du", "df", "date", "cal", "whoami", "id", "hostname", "uname", "sw_vers", "uptime", "which", "whereis", "type", "echo",
        "printf", "sort", "uniq", "cut", "tr", "sed", "jq", "column", "nl", "basename", "dirname", "realpath", "readlink",
        "ps", "pgrep", "lsof", "mdfind", "mdls", "diff", "cmp", "md5", "shasum", "true", "test", "git", "system_profiler",
        "ioreg", "pmset", "top", "vm_stat", "sysctl", "lsappinfo", "plutil", "xxd", "strings", "man", "tldr",
    ]
    private static let gitReaders: Set<String> = [
        "status", "log", "diff", "show", "branch", "remote", "tag", "blame", "ls-files", "rev-parse", "describe", "shortlog", "stash list",
    ]

    static func risk(of command: String) -> Risk {
        let whole = NSRange(command.startIndex..., in: command)
        for (pattern, reason) in never {
            if let found = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               found.firstMatch(in: command, range: whole) != nil { return .never(reason) }
        }
        // Anything written, substituted or run in the background is not just looking.
        for mark in [">", "$(", "`", "<(", "&\n"] where command.contains(mark) { return .ask }
        if command.hasSuffix("&") { return .ask }
        let pieces = command.components(separatedBy: CharacterSet(charactersIn: "|;&\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        for piece in pieces {
            let words = piece.split(separator: " ").map(String.init)
            guard let first = words.first, !first.contains("="), readers.contains(first) else { return .ask }
            let flags = words.dropFirst()
            switch first {
            case "git":
                let verb = flags.first { !$0.hasPrefix("-") } ?? ""
                if !gitReaders.contains(verb) || (["branch", "remote", "tag"].contains(verb) && flags.count > 1 && !flags.dropFirst().allSatisfy { $0.hasPrefix("-") && !["-d", "-D", "-m", "-M", "-f"].contains($0) }) {
                    return .ask
                }
            case "find", "fd":
                if flags.contains(where: { ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-x", "--exec", "-X", "--exec-batch"].contains($0) }) { return .ask }
            case "sed":
                if flags.contains(where: { $0.hasPrefix("-i") || $0 == "--in-place" }) { return .ask }
            case "sort":
                if flags.contains(where: { $0.hasPrefix("-o") || $0 == "--output" }) { return .ask }
            case "pmset":
                if flags.first != "-g" { return .ask }
            case "sysctl":
                if flags.contains(where: { $0 == "-w" || $0.contains("=") }) { return .ask }
            case "plutil":
                if flags.first != "-p" { return .ask }
            case "top":
                if !flags.contains("-l") { return .ask }
            case "less", "man":
                return .ask
            default: break
            }
        }
        return .safe
    }

    /// Runs the call the model made, after the gates. The text goes back to the model.
    static func execute(_ input: [String: Any]) async -> (text: String, failed: Bool) {
        let command = (input["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let why = input["why"] as? String ?? ""
        guard !command.isEmpty else { return ("No command given.", true) }
        switch risk(of: command) {
        case .never(let reason):
            log("terminal: refused (\(reason)): \(command)")
            return ("Refused: this command \(reason), and such commands are never run from here. Do not look for "
                + "another way to do the same thing: tell the user in one phrase that they have to do it themselves.", true)
        case .ask:
            let agreed = await Approvals.shared.ask(command, why: why)
            log("terminal: the user \(agreed ? "allowed" : "declined"): \(command)")
            guard agreed else { return ("The user declined to run this command. Do not ask again; go on without it or stop.", true) }
        case .safe:
            log("terminal: \(command)")
        }
        return await run(command)
    }

    private static func run(_ command: String) async -> (text: String, failed: Bool) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let task = Process(), pipe = Pipe()
                task.executableURL = URL(fileURLWithPath: "/bin/zsh")
                task.arguments = ["-lc", command]
                task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                task.standardOutput = pipe
                task.standardError = pipe
                task.standardInput = FileHandle.nullDevice
                do { try task.run() } catch {
                    continuation.resume(returning: ("Could not start: \(error.localizedDescription)", true))
                    return
                }
                let limit = DispatchWorkItem { if task.isRunning { task.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit)
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                task.waitUntilExit()
                limit.cancel()
                let timedOut = task.terminationReason == .uncaughtSignal
                var text = output.count > 12000 ? String(output.prefix(12000)) + "\n… cut at 12000 characters" : output
                if text.isEmpty { text = "(no output)" }
                if timedOut { text += "\nStopped: it ran longer than 60 seconds." }
                else if task.terminationStatus != 0 { text += "\nExit code \(task.terminationStatus)." }
                log("terminal: exit \(task.terminationStatus), \(output.count) characters")
                continuation.resume(returning: (text, timedOut || task.terminationStatus != 0))
            }
        }
    }
}
