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
        (#"\.ssh/(?:id_|.*_(?:rsa|ed25519|ecdsa)\b)(?!\S*\.pub)|\.config/tellyou/(?!memory\.md)|\.aws/credentials|\.netrc|\.gnupg/|(?:^|[\s/])\.env(?:\.\w+)?(?:\s|$)|Cookies\.binarycookies|Login Data|key4\.db"#, "reads keys or passwords"),
        (#"\b(?:curl|wget)\b[^;&]*\|\s*(?:sudo\s+)?(?:ba|z|da|k)?sh\b|\b(?:ba|z)?sh\s+<\s*\(\s*(?:curl|wget)"#, "runs code straight from the net"),
        (#"\b(?:chmod|chown)\s+(?:-[a-zA-Z]+\s+)*\S+\s+(?:/|~|\$HOME)/?(?:\s|$)"#, "changes rights on a whole system or home folder"),
        (#"\bkillall?\s+(?:-\S+\s+)*(?:WindowServer|loginwindow|launchd|kernel_task)\b|\bkill\s+(?:-\S+\s+)*-?1(?:\s|$)"#, "kills the system"),
        (#"\bgit\s+push\b[^;&|]*(?:--force(?!-with-lease)|\s-f(?:\s|$))"#, "force-pushes over a remote branch"),
        (#">\s*(?:/etc/|/System/|/usr/(?!local)|/bin/|/sbin/)|\b(?:crontab\s+-r|history\s+-c)\b"#, "changes system files"),
    ]

    /// Commands that only look: run without asking, and without a shell, when every argument
    /// is plain and points at nothing private. Anything else waits for the user's yes.
    private static let readers: Set<String> = [
        "ls", "pwd", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "find", "tree", "stat", "file",
        "du", "df", "date", "cal", "whoami", "id", "hostname", "uname", "sw_vers", "uptime", "which", "whereis", "type", "echo",
        "printf", "sort", "uniq", "cut", "tr", "jq", "column", "nl", "basename", "dirname", "realpath", "readlink",
        "ps", "pgrep", "lsof", "mdfind", "mdls", "diff", "cmp", "md5", "shasum", "true", "test", "git", "system_profiler",
        "ioreg", "pmset", "top", "vm_stat", "sysctl", "lsappinfo", "plutil", "strings",
    ]
    /// Of these, the ones that show names and sizes, not what is inside files.
    private static let listers: Set<String> = [
        "ls", "find", "tree", "stat", "du", "df", "mdfind", "realpath", "readlink", "basename", "dirname", "which", "whereis",
        "type", "echo", "printf", "test", "pwd",
    ]
    /// Not "remote": an address there can carry a token.
    private static let gitReaders: Set<String> = ["status", "log", "branch", "tag", "ls-files", "rev-parse", "describe", "shortlog"]
    private static let folders = ["/usr/bin", "/bin", "/usr/sbin", "/sbin", "/opt/homebrew/bin", "/usr/local/bin"]
    /// What a command run without a shell may be written with: no quotes, variables, globs,
    /// brackets or redirections, so the words checked are exactly the words run.
    private static let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _-./,:=@+%~|")

    /// A command as programs with their arguments, joined by pipes, when it is plain enough to
    /// run without a shell.
    static func pipeline(of command: String) -> [[String]]? {
        guard command.unicodeScalars.allSatisfy(plain.contains) else { return nil }
        let pieces = command.components(separatedBy: "|").map { $0.split(separator: " ").map(String.init) }
        return pieces.contains { $0.isEmpty } ? nil : pieces
    }

    private static func binary(_ name: String) -> String? {
        folders.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path

    private static func expanded(_ word: String) -> String {
        word == "~" || word.hasPrefix("~/") ? NSString(string: word).expandingTildeInPath : word
    }

    /// Whether a word, read as a path, leads to the user's hidden folders or Library, where
    /// keys, tokens and app data live, or, for a command that reads contents, to the whole home.
    private static func isPrivate(_ word: String, readsContents: Bool) -> Bool {
        // One spelling for the path and for home: the disk does not tell cases apart, and the
        // same files are also seen under the data volume.
        func canonical(_ path: String) -> String {
            let lowered = path.lowercased()
            return lowered.hasPrefix("/system/volumes/data/") ? String(lowered.dropFirst("/system/volumes/data".count)) : lowered
        }
        let real = URL(fileURLWithPath: expanded(word), relativeTo: URL(fileURLWithPath: home)).standardizedFileURL.resolvingSymlinksInPath().path
        var isFolder: ObjCBool = false
        // A command that reads contents is given files, never a whole folder to go through.
        if readsContents, FileManager.default.fileExists(atPath: real, isDirectory: &isFolder), isFolder.boolValue { return true }
        let path = canonical(real), home = canonical(home)
        if path == home || home.hasPrefix(path == "/" ? "/" : path + "/") { return readsContents }
        guard path.hasPrefix(home + "/") else { return false }
        let inside = path.dropFirst(home.count + 1).split(separator: "/")
        return inside.first == "library" || inside.contains { $0.hasPrefix(".") }
    }

    static func risk(of command: String) -> Risk {
        let whole = NSRange(command.startIndex..., in: command)
        for (pattern, reason) in never {
            if let found = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               found.firstMatch(in: command, range: whole) != nil { return .never(reason) }
        }
        guard let pieces = pipeline(of: command) else { return .ask }
        for words in pieces {
            let first = words[0], flags = Array(words.dropFirst())
            guard readers.contains(first), binary(first) != nil else { return .ask }
            for word in flags {
                // "--file=path" is checked as its path; a flag alone points nowhere.
                let value = word.contains("=") ? String(word[word.index(after: word.firstIndex(of: "=")!)...]) : word
                // A short flag with something stuck to it ("-f.zshrc") may be naming a file.
                if value.hasPrefix("-"), !value.hasPrefix("--"), value.count > 2, value.contains(where: { "/~.".contains($0) }) { return .ask }
                if value.hasPrefix("-") || value.isEmpty { continue }
                if isPrivate(value, readsContents: !listers.contains(first)) { return .ask }
                // A file that by its name holds a key or a password is not read without a yes.
                if !listers.contains(first),
                   value.firstMatch(of: #/(?i)secret|credential|passw|token|keystore|keychain|\.(pem|key|p12|pfx|kdbx|jks|ovpn)$|id_(rsa|ed25519|ecdsa)/#) != nil { return .ask }
            }
            let named = flags.filter { !$0.hasPrefix("-") }
            // Long options can be shortened ("--rec" is "--recursive"), so for the commands
            // with dangerous ones only the exact names known to be harmless pass.
            if ["grep", "egrep", "fgrep", "diff", "file", "tree", "git", "uniq"].contains(first) {
                let known: Set<String> = ["--oneline", "--all", "--graph", "--decorate", "--stat", "--short", "--name-only", "--name-status",
                                          "--abbrev-ref", "--show-toplevel", "--list", "--show-current", "--tags", "--no-merges", "--count",
                                          "--ignore-case", "--line-number", "--invert-match", "--brief", "--mime-type"]
                let valued = ["--since=", "--until=", "--author=", "--max-count=", "--format=", "--pretty=", "--grep="]
                for word in flags where word.hasPrefix("--") {
                    if !known.contains(word), !(first == "git" && valued.contains { word.hasPrefix($0) }) { return .ask }
                }
            }
            switch first {
            case "git":
                // The verb comes first: no "-c" settings before it, nothing that runs a helper.
                guard let verb = flags.first, gitReaders.contains(verb) else { return .ask }
                let rest = flags.dropFirst()
                if rest.contains(where: { word in ["--output", "--exec", "--upload-pack", "--ext-diff", "--textconv", "-p", "-u", "--patch", "-L", "-o", "-c"].contains { word.hasPrefix($0) } }) { return .ask }
                if ["branch", "tag"].contains(verb), !rest.allSatisfy({ ["-v", "-vv", "-a", "-r", "-l", "--list", "--all", "--show-current"].contains($0) }) { return .ask }
            case "find":
                if flags.contains(where: { word in ["-delete", "-exec", "-ok", "-fprint", "-fls"].contains { word.hasPrefix($0) } }) { return .ask }
            case "sort":
                // Only the flags known to order lines: "-o" writes a file, others run programs.
                for word in flags where word.hasPrefix("-") {
                    if word.wholeMatch(of: #/-[bdfghinrRsuVM]+|-k[0-9.,a-zA-Z]*|-t.?/#) == nil { return .ask }
                }
            case "uniq":
                // A second file name is where it writes.
                if named.filter({ Int($0) == nil }).count > 1 { return .ask }
            case "tree":
                // "-o" writes a file and "-R" leaves files in every folder, also inside "-ao".
                if flags.contains(where: { $0.hasPrefix("--o") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(where: { "oR".contains($0) })) }) { return .ask }
            case "file":
                if flags.contains(where: { $0.hasPrefix("--compile") || $0.hasPrefix("--files-from") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(where: { "Cf".contains($0) })) }) { return .ask }
            case "grep", "egrep", "fgrep":
                if flags.contains(where: { $0.hasPrefix("--file") || $0.hasPrefix("--recursive") || $0.hasPrefix("--directories") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains(where: { "frRd".contains($0) })) }) { return .ask }
            case "diff":
                if flags.contains(where: { $0.hasPrefix("--recursive") || $0.hasPrefix("--from-file") || $0.hasPrefix("--to-file") || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("r")) }) { return .ask }
            case "ps":
                // "e" and "E" print every process's environment, and keys are kept there.
                if flags.contains(where: { $0.contains("e") || $0.contains("E") }) { return .ask }
            case "date":
                if !flags.allSatisfy({ $0.hasPrefix("+") || $0 == "-u" }) { return .ask }
            case "hostname":
                if !flags.isEmpty { return .ask }
            case "pmset":
                if flags.first != "-g" { return .ask }
            case "sysctl":
                if flags.contains(where: { $0 == "-w" || $0.contains("=") }) { return .ask }
            case "plutil":
                if flags.first != "-p" { return .ask }
            case "top":
                if !flags.contains("-l") { return .ask }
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
            // Checked word by word, so it runs word by word: no shell reads it again.
            if let pieces = pipeline(of: command) { return await run(pieces.map(program)) }
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-lc", command]
        return await run([task])
    }

    private static func program(_ words: [String]) -> Process {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary(words[0]) ?? "/usr/bin/false")
        task.arguments = words.dropFirst().map(expanded)
        if words[0] == "git" {
            // A folder's own git settings can name programs to run: those are switched off.
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_CONFIG_COUNT"] = "2"
            environment["GIT_CONFIG_KEY_0"] = "core.fsmonitor"
            environment["GIT_CONFIG_VALUE_0"] = "false"
            environment["GIT_CONFIG_KEY_1"] = "core.pager"
            environment["GIT_CONFIG_VALUE_1"] = "cat"
            environment["GIT_OPTIONAL_LOCKS"] = "0"
            task.environment = environment
        }
        return task
    }

    /// Runs the programs as one pipe, the first feeding the next, and returns what came out.
    private static func run(_ tasks: [Process]) async -> (text: String, failed: Bool) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let pipe = Pipe()
                var input: Any = FileHandle.nullDevice
                for (index, task) in tasks.enumerated() {
                    task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                    task.standardInput = input
                    // Each gets its own copy of the writing end: a launch closes the one it was given.
                    let out = pipe.fileHandleForWriting.fileDescriptor
                    task.standardError = FileHandle(fileDescriptor: dup(out), closeOnDealloc: true)
                    if index == tasks.count - 1 {
                        task.standardOutput = FileHandle(fileDescriptor: dup(out), closeOnDealloc: true)
                    } else {
                        let link = Pipe()
                        task.standardOutput = link
                        input = link
                    }
                }
                do { try tasks.forEach { try $0.run() } } catch {
                    tasks.filter(\.isRunning).forEach { $0.terminate() }
                    try? pipe.fileHandleForWriting.close()
                    continuation.resume(returning: ("Could not start: \(error.localizedDescription)", true))
                    return
                }
                let task = tasks[tasks.count - 1]
                let limit = DispatchWorkItem { tasks.filter(\.isRunning).forEach { $0.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit)
                // The writing ends stay open here too: closed, so reading can end.
                tasks.forEach { ($0.standardError as? FileHandle)?.closeFile(); ($0.standardOutput as? FileHandle)?.closeFile() }
                try? pipe.fileHandleForWriting.close()
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                tasks.forEach { $0.waitUntilExit() }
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
