import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let settings = NotchPanel()
    private let suggestions = SuggestionPanel()
    private let hotkey = Hotkey()
    private var pipeline: Pipeline?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "◤"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(openSettings)

        do {
            pipeline = Pipeline(config: try Config.load())
        } catch {
            log("config error: \(error)")
        }

        settings.onClear = { [weak self] in self?.pipeline?.clearDrawings() }
        settings.model.onAccept = { [weak self] in self?.pipeline?.doPendingStep() }
        settings.model.onStop = { [weak self] in self?.pipeline?.stopAll(by: "the stop button") }
        settings.model.onNewSession = { [weak self] in self?.pipeline?.newSession() }
        pipeline?.onPhase = { [weak self] phase in
            let status: String?
            switch phase {
            case .listening: status = "Слушаю…"
            case .thinking: status = "Думаю…"
            case .speaking: status = "Отвечаю…"
            case .idle:
                status = self?.pipeline?.isDriving == true ? "Управляю · esc"
                    : self?.pipeline?.isTalkOpen == true ? "Слушаю дальше · esc"
                    : JobCenter.shared.needsUser ? "Нужен ты" : JobCenter.shared.isWorking ? "Работаю в фоне" : nil
            }
            self?.settings.setStatus(status)
        }
        pipeline?.onSuggestions = { [weak self] questions, _ in
            self?.suggestions.show(questions)
        }
        suggestions.model.onAsk = { [weak self] question in
            self?.suggestions.show([])
            if question == Pipeline.driveLabel {
                self?.pipeline?.startDriving()
            } else {
                self?.pipeline?.ask(question)
            }
        }
        // A typed request: the panel goes first, so it is not in the picture of the screen.
        // The panel is not in the picture of the screen, so the chat stays open while it answers.
        settings.model.onAsk = { [weak self] question in self?.pipeline?.ask(question) }
        pipeline?.onDrive = { [weak self] in self?.settings.close() }
        settings.model.apps = pipeline?.apps
        Approvals.shared.onChange = { [weak self] isWaiting in
            if isWaiting { self?.settings.open() } else { self?.settings.close() }
        }
        settings.model.onWake = { [weak self] isOn in self?.pipeline?.listenForName(isOn) }
        if UserDefaults.standard.object(forKey: "wake") as? Bool ?? true { pipeline?.listenForName(true) }
        hotkey.onDoubleControl = { [weak self] in self?.settings.compose() }
        hotkey.onPress = { [weak self] in self?.pipeline?.hotkeyPressed() }
        hotkey.onRelease = { [weak self] in self?.pipeline?.hotkeyReleased() }

        let permissions = settings.permissions
        log("permissions: microphone \(permissions.microphone), screen \(permissions.screenRecording), accessibility \(permissions.accessibility)")
        if !permissions.allGranted || ProcessInfo.processInfo.environment["TELLYOU_SETTINGS"] != nil { settings.open() }

        if let testCombo = ProcessInfo.processInfo.environment["TELLYOU_UNDOTEST"] {
            // Three undos, then three redos, only while Resolve is in front.
            for (index, combo) in [testCombo].enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(index) * 1.5) {
                    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
                    guard front == "com.blackmagic-design.DaVinciResolve" else {
                        log("undotest skipped, in front: \(front)")
                        return
                    }
                    let restore = Keyboard.useLatinLayout()
                    Keyboard.press(combo)
                    usleep(300_000)
                    restore()
                    log("undotest: \(combo)")
                }
            }
        }
        if ProcessInfo.processInfo.environment["TELLYOU_KEYTEST"] != nil {
            // Types a line and undoes it, but only into TextEdit, so nothing else is touched.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.TextEdit" else {
                    log("keytest skipped: TextEdit is not in front")
                    return
                }
                Keyboard.type("tellyou typed this")
                log("keytest: typed")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.TextEdit" else { return }
                    Keyboard.press("cmd+a")
                    usleep(300_000)
                    Keyboard.press("delete")
                    usleep(300_000)
                    Keyboard.type("abc")
                    usleep(300_000)
                    Keyboard.press("cmd+z")
                    log("keytest: pressed cmd+a, delete, typed abc, cmd+z")
                }
            }
        }
        if ProcessInfo.processInfo.environment["TELLYOU_FORMS"] != nil { pipeline?.testForms() }
        if ProcessInfo.processInfo.environment["TELLYOU_SCROLL"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 11) { [weak self] in self?.pipeline?.testScroll() }
        }
        if ProcessInfo.processInfo.environment["TELLYOU_OBSERVE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 26) { [weak self] in self?.pipeline?.testObserve() }
        }
        if ProcessInfo.processInfo.environment["TELLYOU_DEMO"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.pipeline?.showDemo()
                self?.settings.setStatus("Отвечаю…")
            }
        }

        if let question = ProcessInfo.processInfo.environment["TELLYOU_ASK"] {
            // Several questions, split by "|", come 45 s apart: one conversation in a row.
            for (index, one) in question.split(separator: "|").enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(index) * 45) { [weak self] in
                    self?.pipeline?.ask(String(one))
                }
            }
        }

        startHotkeyWhenAllowed()
    }

    @objc private func openSettings() {
        settings.open()
    }

    /// The event tap only receives keys once Accessibility is granted, so wait for it.
    private func startHotkeyWhenAllowed() {
        if AXIsProcessTrusted() && hotkey.start() {
            log("hotkey ready")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.startHotkeyWhenAllowed()
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
