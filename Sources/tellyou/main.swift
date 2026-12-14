import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let settings = NotchPanel()
    private let suggestions = SuggestionPanel()
    private let welcome = Welcome()
    private let hotkey = Hotkey()
    private var pipeline: Pipeline?
    private var isIdle = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // The mark in the menu bar, tinted by the system like any other menu bar icon.
        if let url = Bundle.main.url(forResource: "tray", withExtension: "svg"), let mark = NSImage(contentsOf: url) {
            mark.size = NSSize(width: 18, height: 18)
            mark.isTemplate = true
            statusItem.button?.image = mark
        } else {
            statusItem.button?.title = "◤"
        }
        statusItem.button?.toolTip = "tellyou"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(openSettings)

        pipeline = Pipeline()

        settings.onClear = { [weak self] in self?.pipeline?.clearDrawings() }
        settings.model.onAccept = { [weak self] in self?.pipeline?.doPendingStep() }
        settings.model.onStop = { [weak self] in self?.pipeline?.stopAll(by: "the stop button") }
        settings.model.onNewSession = { [weak self] in self?.pipeline?.newSession() }
        pipeline?.onPhase = { [weak self] phase in
            self?.isIdle = phase == .idle
            let status: String?
            switch phase {
            case .listening: status = t("Listening…")
            case .thinking: status = t("Thinking…")
            case .speaking: status = t("Answering…")
            case .idle:
                status = self?.pipeline?.isDriving == true ? t("Driving · esc")
                    : self?.pipeline?.isTalkOpen == true ? t("Still listening · esc")
                    : JobCenter.shared.needsUser ? t("Your turn") : JobCenter.shared.isWorking ? t("Working in the background") : nil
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
        let environment = ProcessInfo.processInfo.environment
        let isFirstRun = !UserDefaults.standard.bool(forKey: "onboarded") || environment["TELLYOU_WELCOME"] != nil
        // A launch for a test goes straight to work, without the opening.
        let isTest = environment.keys.contains { $0.hasPrefix("TELLYOU_") && !["TELLYOU_WELCOME", "TELLYOU_WAKELOG", "TELLYOU_UPDATE_FEED"].contains($0) }
        if !isTest {
            welcome.show(setup: isFirstRun, permissions: permissions) { [weak self] openPanel in
                if openPanel || self?.settings.permissions.allGranted == false { self?.settings.open() }
            }
        } else if !permissions.allGranted || environment["TELLYOU_SETTINGS"] != nil {
            settings.open()
        }
        settings.model.onWelcome = { [weak self] in
            guard let self else { return }
            self.settings.close()
            UserDefaults.standard.set(0, forKey: "welcomeStep")
            self.welcome.show(setup: true, permissions: self.settings.permissions) { [weak self] openPanel in
                if openPanel { self?.settings.open() }
            }
        }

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
                self?.settings.setStatus(t("Answering…"))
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

        Updater.shared.isBusy = { [weak self] in
            guard let self else { return false }
            return !self.isIdle || self.pipeline?.isDriving == true || self.pipeline?.isTalkOpen == true || JobCenter.shared.isWorking
        }
        if !isTest { Updater.shared.start() }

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
