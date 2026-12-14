import AppKit
import AVFoundation
import SwiftUI

/// The three macOS permissions tellyou needs, with their current state.
final class Permissions: ObservableObject {
    @Published var microphone = false
    @Published var screenRecording = false
    @Published var accessibility = false

    var allGranted: Bool { microphone && screenRecording && accessibility }

    func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        screenRecording = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        } else {
            openPrivacyPane("Privacy_Microphone")
        }
    }

    func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    func requestAccessibility() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        openPrivacyPane("Privacy_Accessibility")
    }

    private func openPrivacyPane(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
    }
}

final class NotchModel: ObservableObject {
    @Published var isExpanded = false
    /// Settings are in the panel (true) or the compact status strip (false).
    @Published var showsSettings = false
    /// "Слушаю…", "Думаю…", "Отвечаю…" next to the notch; nil when idle.
    @Published var status: String?
    /// The step the companion can do for the user; nil when there is none.
    @Published var offer: String?
    /// Questions worth asking next, offered under the notch after an answer.
    @Published var suggestions: [String] = []
    /// Which page of the panel is open: "home", "memory" or "connections".
    @Published var tab = "home"
    /// Bumped to put the caret into the text field.
    @Published var focusField = 0
    /// How tall the open panel is, for knowing when the pointer has left it.
    var contentHeight: CGFloat = 320
    /// The user's apps through Composio; nil without a key in the config.
    var apps: Composio?
    var onDismiss: () -> Void = {}
    var onWake: (Bool) -> Void = { _ in }
    var onWelcome: () -> Void = {}
    var onClear: () -> Void = {}
    var onAccept: () -> Void = {}
    var onNewSession: () -> Void = {}
    var onStop: () -> Void = {}
    var onAsk: (String) -> Void = { _ in }
}

/// Lives in the MacBook notch: a status strip while the companion works, an offer to do
/// the marked step, and the settings when the mouse hovers over the notch.
/// A panel that takes the keyboard for its text field without bringing the app forward.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class NotchPanel {
    let permissions = Permissions()
    let model = NotchModel()
    private let panel: NSPanel
    private var timer: Timer?
    private var tickCount = 0
    private var isOpen = false
    private var suggestionsToken = 0
    /// Opened by us, not by hovering: stays until the mouse has visited it once.
    private var isHeldOpen = false
    private let windowSize = CGSize(width: 520, height: 800)
    var onClear: () -> Void {
        get { model.onClear }
        set { model.onClear = newValue }
    }

    init() {
        panel = KeyPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        // Above the menu bar, so the panel visually continues the notch.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let notch = notchRect
        let hostingView = NSHostingView(
            rootView: NotchRoot(permissions: permissions, model: model, notchSize: notch.size)
                .frame(width: windowSize.width, height: windowSize.height, alignment: .top)
        )
        hostingView.frame = NSRect(origin: .zero, size: windowSize)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView
        // One fixed, mostly transparent window: clicks pass through where nothing is drawn.
        let screenFrame = screen.frame
        panel.setFrame(
            NSRect(x: screenFrame.midX - windowSize.width / 2, y: screenFrame.maxY - windowSize.height,
                   width: windowSize.width, height: windowSize.height),
            display: true
        )

        model.onDismiss = { [weak self] in self?.collapse() }
        permissions.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Opens the settings without hovering, e.g. on launch or from the menu bar icon.
    func open() {
        isHeldOpen = true
        expand()
    }

    /// Opens the panel with the caret in the text field, to type a request.
    func compose() {
        model.tab = "home"
        open()
        panel.makeKey()
        model.focusField += 1
    }

    /// Closes the panel now, e.g. before a picture of the screen is taken.
    func close() {
        isHeldOpen = false
        collapse()
    }

    func setStatus(_ status: String?) {
        model.status = status
        layout()
    }

    /// Offers follow-up questions for a while; they leave on their own if ignored.
    func setSuggestions(_ questions: [String]) {
        suggestionsToken += 1
        let token = suggestionsToken
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.suggestions = questions }
        layout()
        guard !questions.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
            guard let self, self.suggestionsToken == token else { return }
            self.setSuggestions([])
        }
    }

    func setOffer(_ offer: String?) {
        model.offer = offer
        layout()
    }

    private var screen: NSScreen {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
    }

    /// The notch in global coordinates. On a screen without one: a strip of the menu bar's centre.
    private var notchRect: CGRect {
        let screen = screen
        let height = max(screen.safeAreaInsets.top, 24)
        var width: CGFloat = 200
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            width = screen.frame.width - left.width - right.width
        }
        return CGRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }

    private func tick() {
        tickCount += 1
        if tickCount % 60 == 0 { permissions.refresh() }

        let mouse = NSEvent.mouseLocation
        if isOpen {
            let depth = model.contentHeight + 24
            let settingsArea = CGRect(x: panel.frame.midX - 244, y: panel.frame.maxY - depth, width: 488, height: depth + 20)
            if settingsArea.contains(mouse) {
                isHeldOpen = false
            } else if !isHeldOpen, !panel.isKeyWindow {
                // While something is being typed it stays, wherever the pointer is.
                collapse()
            }
        } else if notchRect.insetBy(dx: -12, dy: -6).contains(mouse) {
            // A little wider than the notch and past the top edge, where the cursor rests.
            expand()
        }
    }

    /// Hides the window when there is nothing to show.
    private func layout() {
        // Always on screen and see-through: showing the window on hover cost the first frames.
        panel.orderFrontRegardless()
    }

    private func expand() {
        isOpen = true
        model.showsSettings = true
        layout()
        withAnimation(.spring(response: 0.52, dampingFraction: 0.82)) { model.isExpanded = true }
    }

    private func collapse() {
        // A command waiting for a yes keeps the panel open: it must not slip out of sight.
        guard MainActor.assumeIsolated({ Approvals.shared.pending == nil }) else { return }
        isOpen = false
        // The keyboard goes back to the app the user was in.
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 1)) { model.isExpanded = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.isOpen else { return }
            self.model.showsSettings = false
            self.layout()
        }
    }
}

private struct NotchRoot: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var model: NotchModel
    let notchSize: CGSize

    var body: some View {
        // Both layers stay in the tree, so opening is one animation and not a view swap.
        ZStack(alignment: .top) {
            CompactView(model: model, notchSize: notchSize)
                .opacity(!model.isExpanded && model.status != nil ? 1 : 0)
                .allowsHitTesting(!model.isExpanded)
            SettingsView(permissions: permissions, model: model, notchSize: notchSize)
                .frame(width: 460)
                .allowsHitTesting(model.isExpanded)
        }
    }
}

/// The notch grown by a thumb's width on each side: a moving glyph for what the companion is
/// doing on the left, a live dot on the right. No words: the menu bar next to it stays readable.
private struct CompactView: View {
    @ObservedObject var model: NotchModel
    let notchSize: CGSize
    @State private var isPulsing = false
    private let side: CGFloat = 18

    private var status: String { model.status ?? "" }
    private var isDriving: Bool { status.hasPrefix(t("Driving")) }
    private var showsEsc: Bool { status.hasSuffix("esc") }
    private var glyph: String {
        if status.hasPrefix(t("Listening")) { return "waveform" }
        if status.hasPrefix(t("Thinking")) { return "ellipsis" }
        if isDriving { return "cursorarrow.rays" }
        return "speaker.wave.2.fill"
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: glyph)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: model.status != nil)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: side, alignment: .center)
            Spacer().frame(width: notchSize.width)
            Group {
                if showsEsc {
                    // The one thing worth a word here: how to stop it.
                    Text("esc")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.86))
                } else {
                    Circle().fill(accent).frame(width: 6, height: 6).opacity(isPulsing ? 1 : 0.35)
                }
            }
            .frame(width: side, alignment: .center)
        }
        .frame(height: notchSize.height)
        .padding(.horizontal, 9)
        .background(Color.black, in: NotchShape())
        .animation(.easeOut(duration: 0.2), value: status)
        .help(status)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { isPulsing = true }
        }
    }
}

private let accent = Color(red: 0.64, green: 0.44, blue: 1.0)

/// The notch, continued downwards: its top corners curve outwards into the menu bar
/// the way the hardware notch does, the bottom ones are round.
private struct NotchShape: Shape {
    let ear: CGFloat = 9
    func path(in rect: CGRect) -> Path {
        let radius = min(24, max(0, rect.height - ear) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear, y: rect.minY + ear), control: CGPoint(x: rect.minX + ear, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + ear, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + ear + radius, y: rect.maxY), control: CGPoint(x: rect.minX + ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear - radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - ear, y: rect.maxY - radius), control: CGPoint(x: rect.maxX - ear, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - ear, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - ear, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private let tile = Color(white: 0.115)
private let quiet = Color.white.opacity(0.56)

/// A key drawn flat, the way the panel draws everything.
private struct Keycap: View {
    let symbol: String

    var body: some View {
        Text(symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: 22, height: 22)
            .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// An icon in the strip beside the notch: a page of the panel, or something to do.
private struct BarButton: View {
    let icon: String
    let hint: String
    var isOn = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(isOn ? 1 : (isHovered ? 0.85 : 0.5)))
                .frame(width: 28, height: 24)
                .background(.white.opacity(isOn ? 0.16 : (isHovered ? 0.08 : 0)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(hint)
        .accessibilityLabel(hint)
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }
}

/// A pill: white when it is the chosen one or the thing to do, dark otherwise.
struct ChipStyle: ButtonStyle {
    var isOn = false
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isOn ? Color.black : .white.opacity(0.86))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(isOn ? Color.white : .white.opacity(isHovered ? 0.17 : 0.1), in: Capsule(style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.75), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// A small switch in the app's colour: the system one goes grey in a panel that is not in front.
struct Switch: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { isOn.toggle() } } label: {
            Capsule(style: .continuous)
                .fill(isOn ? accent : .white.opacity(0.16))
                .frame(width: 32, height: 19)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 15, height: 15).padding(2)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? t("on") : t("off"))
    }
}

/// A round button with a cross or a bin at the end of a row.
private struct RowButton: View {
    let icon: String
    let hint: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white.opacity(isHovered ? 0.95 : 0.5))
                .frame(width: 22, height: 22)
                .background(.white.opacity(isHovered ? 0.18 : 0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(hint)
        .accessibilityLabel(hint)
    }
}

private struct SettingsView: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var model: NotchModel
    @ObservedObject private var approvals = Approvals.shared
    let notchSize: CGSize
    /// Read here so the whole panel is drawn again when the language changes.
    @AppStorage("language") private var language = Lang.code

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The strip beside the notch: the pages on the left, what to do on the right.
            HStack(spacing: 2) {
                BarButton(icon: "bubble.left.fill", hint: t("Ask"), isOn: model.tab == "home") { show("home") }
                BarButton(icon: "brain", hint: t("Memory"), isOn: model.tab == "memory") { show("memory") }
                BarButton(icon: "puzzlepiece.extension.fill", hint: t("Connections"), isOn: model.tab == "connections") { show("connections") }
                BarButton(icon: "gearshape.fill", hint: t("Settings"), isOn: model.tab == "setup") { show("setup") }
                Spacer(minLength: 0)
                if model.status != nil {
                    BarButton(icon: "stop.fill", hint: t("Stop: go quiet and stop listening")) { model.onStop() }
                        .transition(.blurReplace)
                }
                BarButton(icon: "plus.bubble", hint: t("New session")) { model.onNewSession() }
                BarButton(icon: "eraser", hint: t("Clear the drawings")) { model.onClear() }
                BarButton(icon: "arrow.clockwise", hint: t("Restart"), action: relaunch)
                BarButton(icon: "power", hint: t("Quit")) { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 18)
            .frame(height: max(notchSize.height, 30))

            if let request = approvals.pending {
                CommandCard(request: request)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .transition(.blurReplace)
            }

            Group {
                switch model.tab {
                case "memory": MemoryPage(model: model)
                case "connections": ConnectionsPage(model: model)
                case "setup": SettingsPage(permissions: permissions, model: model)
                default: HomePage(permissions: permissions, model: model)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .id(language)
        }
        .environment(\.colorScheme, .dark)
        .tint(accent)
        // The words come into focus as the glass opens: out of a blur, a little smaller, and
        // never outside the shape that is still growing.
        .modifier(Arrive(progress: model.isExpanded ? 1 : 0))
        .mask(alignment: .top) {
            GeometryReader { proxy in
                NotchShape()
                    .frame(width: model.isExpanded ? proxy.size.width : notchSize.width + 18,
                           height: model.isExpanded ? proxy.size.height : notchSize.height)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        // The notch itself grows into the panel: one black shape, from the notch's own size.
        .background(alignment: .top) {
            GeometryReader { proxy in
                // The glow is laid over the shape, so it never makes the shape bigger than the notch.
                NotchShape().fill(.black).overlay(alignment: .bottom) {
                    // The app's colour, lying low on the bottom edge.
                    Ellipse()
                        .fill(accent)
                        .frame(width: 285, height: 46)
                        .blur(radius: 34)
                        .offset(y: 30)
                        .opacity(model.isExpanded ? 0.5 : 0)
                }
                .clipShape(NotchShape())
                .frame(width: model.isExpanded ? proxy.size.width : notchSize.width + 18,
                       height: model.isExpanded ? proxy.size.height : notchSize.height)
                .frame(maxWidth: .infinity, alignment: .top)
                // Its edge is soft while it moves and sharp at both ends, like glass settling.
                .modifier(Settle(progress: model.isExpanded ? 1 : 0))
                .shadow(color: .black.opacity(model.isExpanded ? 0.45 : 0), radius: 22, y: 12)
                .onChange(of: proxy.size.height, initial: true) { _, height in model.contentHeight = height }
            }
        }
    }

    private func show(_ tab: String) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { model.tab = tab }
    }

    private func relaunch() { relaunchApp() }
}

/// Starts a fresh copy of the app and closes this one: for settings read once at launch.
func relaunchApp() {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    task.arguments = ["-n", Bundle.main.bundlePath]
    try? task.run()
    NSApp.terminate(nil)
}

/// The panel's contents on their way in: blurred and slightly small at first, sharp at the end.
private struct Arrive: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let shown = min(max(progress, 0), 1)
        content
            // Seen early and very soft, so the blur is what the eye reads first.
            .opacity(min(1, max(0, (shown - 0.06) / 0.6)))
            .blur(radius: (1 - shown) * 38)
            .scaleEffect(0.93 + 0.07 * shown, anchor: .top)
    }
}

/// The shape blurs in the middle of its way and is sharp when closed and when open.
private struct Settle: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.blur(radius: sin(min(max(progress, 0), 1) * .pi) * 9)
    }
}

/// The first page: the conversation, the jobs handed off in it, and a field to type into.
private struct HomePage: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var model: NotchModel
    @ObservedObject private var chat = Chat.shared
    @State private var draft = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if chat.lines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(t("Ask by voice or type")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                    Text(t("Hold ⌃⌥ and speak, say “tellyou, …” or type here. Big jobs, like sorting mail or building a spreadsheet, go to the background and I tell you when they are done."))
                        .font(.system(size: 12.5)).foregroundStyle(quiet).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(chat.lines) { line in
                                if let job = line.job {
                                    JobCard(job: job)
                                } else {
                                    Bubble(text: line.text, isMine: line.role == .user)
                                }
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.never)
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 300)
                    .onChange(of: chat.lines.last?.text) { reader.scrollTo("end", anchor: .bottom) }
                    .onChange(of: chat.lines.count) { withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo("end", anchor: .bottom) } }
                }
            }

            if !permissions.allGranted {
                Button { withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { model.tab = "setup" } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        Text(t("Permissions are missing - open settings")).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color(red: 1, green: 0.78, blue: 0.4))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField(t("Ask, or ask me to do it"), text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.95))
                    .focused($isTyping)
                    .onSubmit(send)
                    .onExitCommand { model.onDismiss() }
                    .padding(.vertical, 5)
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(isEmpty ? .white.opacity(0.35) : Color(red: 0.08, green: 0.04, blue: 0.18))
                        .frame(width: 26, height: 26)
                        .background(isEmpty ? Color.white.opacity(0.1) : accent, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(isEmpty)
                .accessibilityLabel(t("Send"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 7)
            .padding(.vertical, 7)
            .background(tile, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isTyping ? accent.opacity(0.6) : .white.opacity(0.07), lineWidth: 1))
            .animation(.easeOut(duration: 0.15), value: isTyping)
            .animation(.easeOut(duration: 0.15), value: isEmpty)
        }
        .onChange(of: model.focusField) { isTyping = true }
        .onChange(of: model.isExpanded) { _, isOpen in if !isOpen { isTyping = false } }
    }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        guard !isEmpty else { return }
        model.onAsk(draft.trimmingCharacters(in: .whitespacesAndNewlines))
        draft = ""
    }
}

/// One thing said: the user's on the right in the app's colour, the companion's on the left.
private struct Bubble: View {
    let text: String
    let isMine: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .lineSpacing(2)
            .foregroundStyle(.white.opacity(isMine ? 1 : 0.92))
            .textSelection(.enabled)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isMine ? Color(red: 0.4, green: 0.25, blue: 0.84) : Color(white: 0.15),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(maxWidth: 330, alignment: isMine ? .trailing : .leading)
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
    }
}

/// A job in the conversation: its name, what it is doing now, and what came of it.
/// A terminal command that waits for a yes: what it is for, the command itself, two buttons.
private struct CommandCard: View {
    let request: Approvals.Request

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "terminal.fill").font(.system(size: 13)).foregroundStyle(accent)
                Text(request.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
            }
            if !request.why.isEmpty {
                Text(request.why).font(.system(size: 12)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                Text(request.command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 84)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(t("Cancel")) { Approvals.shared.resolve(false) }.buttonStyle(ChipStyle())
                Button(request.yes) { Approvals.shared.resolve(true) }.buttonStyle(ChipStyle(isOn: true))
            }
        }
        .padding(14)
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(accent.opacity(0.45), lineWidth: 1))
    }
}

private struct JobCard: View {
    @ObservedObject var job: Job

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Group {
                    switch job.state {
                    case .working: ProgressView().controlSize(.small).scaleEffect(0.7)
                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
                    case .yourTurn: Image(systemName: "hand.raised.fill").foregroundStyle(accent)
                    case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color(red: 1, green: 0.62, blue: 0.55))
                    case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(quiet)
                    }
                }
                .font(.system(size: 15))
                .frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                    Text(job.state == .yourTurn ? t("Your turn: %@", job.step) : job.step)
                        .font(.system(size: 11.5)).foregroundStyle(quiet).lineLimit(2)
                        .contentTransition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: job.step)
                }
                Spacer(minLength: 0)
                switch job.state {
                case .working:
                    Button(t("Stop")) { JobCenter.shared.stop(job) }.buttonStyle(ChipStyle())
                case .yourTurn:
                    if let link = job.link {
                        Button(t("Open")) { NSWorkspace.shared.open(link) }.buttonStyle(ChipStyle(isOn: true))
                    }
                    Button(t("Continue")) { JobCenter.shared.keepGoing(job) }.buttonStyle(ChipStyle(isOn: job.link == nil))
                case .failed, .stopped:
                    Button(t("Retry")) { JobCenter.shared.keepGoing(job) }.buttonStyle(ChipStyle())
                case .done:
                    EmptyView()
                }
            }
            if !job.result.isEmpty {
                Text(job.result)
                    .font(.system(size: 12.5))
                    .lineSpacing(2)
                    .foregroundStyle(.white.opacity(0.88))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 30)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// How to call it and how it talks, and the permissions it runs on.
private struct SetupPage: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var model: NotchModel
    @AppStorage("voiceKind") private var voiceKind = Voice.gender
    @AppStorage("unfiltered") private var unfiltered = Voice.isUnfiltered
    @AppStorage("wake") private var wake = true
    @AppStorage("captions") private var captions = Config.captions
    @AppStorage("talkSeconds") private var talkSeconds = 120.0
    @AppStorage("napMinutes") private var napMinutes = 15.0
    @AppStorage("language") private var language = Lang.code
    @AppStorage("autoUpdate") private var autoUpdate = true
    @ObservedObject private var updater = Updater.shared

    private var isUpdating: Bool {
        if case .installing = updater.state { return true }
        return updater.state == .checking
    }

    /// The version in use, or what the last look for a new one found.
    private var updateLine: String {
        switch updater.state {
        case .idle: return t("Version %@", Updater.current)
        case .checking: return t("Looking for a new version…")
        case .latest: return t("Version %@ is the latest", Updater.current)
        case .available(let version): return t("Version %@ is out", version)
        case .installing(let version): return t("Installing %@…", version)
        case .failed(let why): return t("Update failed: %@", why)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !permissions.allGranted {
                VStack(spacing: 12) {
                    grant(t("Microphone"), t("to hear the question"), permissions.microphone, permissions.requestMicrophone)
                    grant(t("Screen Recording"), t("to see the screen, restart after granting"), permissions.screenRecording, permissions.requestScreenRecording)
                    grant(t("Accessibility"), t("to catch keys and clicks"), permissions.accessibility, permissions.requestAccessibility)
                }
                .padding(14)
                .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            // Three ways to call it.
            VStack(spacing: 0) {
                way(keys: ["\u{2303}", "\u{2325}"], t("Hold and speak"), t("a short press clears the drawings"))
                Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.leading, 68)
                way(keys: ["\u{2303}", "\u{2303}"], t("Press twice and type"), nil)
                Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.leading, 68)
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(wake ? accent : quiet)
                        .frame(width: 46, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t("Say “tellyou, …”")).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                        Text(wake ? t("listening for the name, the sound stays on the Mac") : t("off")).font(.system(size: 11)).foregroundStyle(quiet)
                    }
                    Spacer(minLength: 0)
                    Switch(title: t("Listen for the name"), isOn: $wake)
                }
                .padding(.horizontal, 14)
                .frame(height: 50)
            }
            .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onChange(of: wake) { _, isOn in model.onWake(isOn) }
            VStack(spacing: 0) {
                row(t("Language")) {
                    Dropdown(title: Lang.all.first { $0.code == Lang.code }!.name, options: Lang.all.map { ($0.code, $0.name) }, picked: Lang.code) { language = $0 }
                }
                line
                row(t("Voice")) {
                    Dropdown(title: t(voiceKind == "female" ? "Female" : "Male"),
                             options: [("male", t("Male")), ("female", t("Female"))], picked: voiceKind) { voiceKind = $0 }
                }
                line
                row(t("Uncensored speech")) { Switch(title: t("Uncensored speech"), isOn: $unfiltered) }
                line
                row(t("Captions at the bottom of the screen")) { Switch(title: t("Captions"), isOn: $captions) }
                line
                row(t("Keep listening without the name after an answer")) {
                    Dropdown(seconds: $talkSeconds, options: [(0, t("Off")), (30, t("30 s")), (120, t("2 min")), (300, t("5 min"))])
                }
                line
                row(t("Release the microphone when idle")) {
                    Dropdown(seconds: $napMinutes, options: [(5, t("5 min")), (15, t("15 min")), (60, t("1 h")), (0, t("Never"))])
                }
                line
                row(t("Get updates automatically")) { Switch(title: t("Get updates automatically"), isOn: $autoUpdate) }
                line
                row(updateLine) {
                    if case .available = updater.state {
                        Button(t("Install")) { Task { await updater.install() } }.buttonStyle(ChipStyle(isOn: true))
                    } else {
                        Button(t("Check now")) { Task { await updater.check() } }.buttonStyle(ChipStyle())
                            .disabled(isUpdating).opacity(isUpdating ? 0.4 : 1)
                    }
                }
                line
                row(t("Welcome tour")) { Button(t("Show")) { model.onWelcome() }.buttonStyle(ChipStyle()) }
            }
            .padding(.horizontal, 14)
            .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            About()
        }
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(.white.opacity(0.92)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: 44)
    }

    private func way(keys: [String], _ title: String, _ note: String?) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 2) { ForEach(Array(keys.enumerated()), id: \.offset) { Keycap(symbol: $0.element) } }
                .frame(width: 46, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(quiet) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: note == nil ? 44 : 50)
    }

    private func grant(_ title: String, _ purpose: String, _ granted: Bool, _ request: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Color(red: 0.35, green: 0.85, blue: 0.5) : .white.opacity(0.35))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                Text(purpose).font(.system(size: 11)).foregroundStyle(quiet)
            }
            Spacer()
            if !granted { Button(t("Grant"), action: request).buttonStyle(ChipStyle(isOn: true)) }
        }
    }
}

/// The three things under the hood, each set on its own: what answers, what hears, what speaks.
private struct SettingsPage: View {
    @ObservedObject var permissions: Permissions
    @ObservedObject var model: NotchModel
    @AppStorage("settingsPart") private var part = "general"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach([("general", "General"), ("answers", "Answers"), ("ear", "Hearing"), ("voice", "Voice"), ("apps", "Apps")], id: \.0) { one in
                        Button(t(one.1)) { part = one.0 }.buttonStyle(ChipStyle(isOn: part == one.0))
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(height: 28)
            // Missing permissions are fixed on the first page, wherever the user was last.
            switch permissions.allGranted ? part : "general" {
            case "answers": AnswersForm()
            case "ear": EarForm()
            case "voice": VoiceForm()
            case "apps": ComposioKey()
            default: SetupPage(permissions: permissions, model: model)
            }
        }
    }
}

/// A setting with its name on the left, so a filled field still says what it is.
private struct FieldRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(quiet).frame(width: 78, alignment: .leading)
            content
        }
    }
}

private struct InputField: View {
    let prompt: String
    @Binding var text: String
    var isSecret = false

    init(_ prompt: String, text: Binding<String>, isSecret: Bool = false) {
        self.prompt = prompt
        _text = text
        self.isSecret = isSecret
    }

    var body: some View {
        Group {
            if isSecret { SecureField(prompt, text: $text) } else { TextField(prompt, text: $text) }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// The last line of a form: the button that saves, and what is in use or what went wrong.
private struct ApplyRow: View {
    let note: String
    var isBad = false
    var isOff = false
    var extra: (title: String, action: () -> Void)?
    let apply: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(t("Apply"), action: apply).buttonStyle(ChipStyle(isOn: true)).disabled(isOff).opacity(isOff ? 0.4 : 1)
            if let extra { Button(extra.title, action: extra.action).buttonStyle(ChipStyle()) }
            Text(note).font(.system(size: 11.5)).lineLimit(2)
                .foregroundStyle(isBad ? Color(red: 1, green: 0.62, blue: 0.55) : quiet)
            Spacer(minLength: 0)
        }
        .padding(.leading, 4)
    }
}

private let speechProviders: [(id: String, title: String)] = [("apple", "This Mac"), ("inworld", "Inworld"), ("openai", "OpenAI API")]
/// The voices to set: the two to pick from, and an optional one for uncensored speech.
private let voiceKinds: [(id: String, title: String)] = [("male", "Male"), ("female", "Female"), ("unfiltered", "Unfiltered")]

/// What turns the question into text.
private struct EarForm: View {
    @State private var draft = Ear.current
    @State private var inworldKey = ""
    @State private var key = ""
    @State private var note: String?
    @State private var isBad = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(speechProviders, id: \.id) { one in
                    Button(one.title) { draft.provider = one.id; note = nil }.buttonStyle(ChipStyle(isOn: draft.provider == one.id))
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                switch draft.provider {
                case "inworld":
                    FieldRow(t("Key")) { InputField(Config.string("inworldApiKey").isEmpty ? t("Inworld key") : t("saved, a new one goes here"), text: $inworldKey, isSecret: true) }
                    FieldRow(t("Model")) { InputField("inworld/inworld-stt-1", text: $draft.model) }
                    hint(t("Get a key at inworld.ai. Hearing and voice share it."))
                case "openai":
                    FieldRow(t("Address")) { InputField("https://api.openai.com/v1", text: $draft.base) }
                    FieldRow(t("Key")) { InputField(draft.key.isEmpty ? t("key, if the server asks for one") : t("saved, a new one goes here"), text: $key, isSecret: true) }
                    FieldRow(t("Model")) { InputField(t("name of the recognition model"), text: $draft.model) }
                    FieldRow(t("Language")) { InputField(t("en, de… empty follows the language in Settings"), text: $draft.language) }
                    hint(t("Any server with /audio/transcriptions works: OpenAI, Groq, your own Whisper."))
                default:
                    FieldRow(t("Language")) { InputField(t("en-US, de-DE… empty follows the language in Settings"), text: $draft.language) }
                    hint(t("The Mac recognises speech itself. No key, the sound goes nowhere. Less accurate than a cloud service."))
                }
            }
            .padding(14)
            .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            ApplyRow(note: note ?? t("In use: %@", title(Ear.current.provider)), isBad: isBad, apply: apply)
        }
    }

    private func title(_ id: String) -> String { speechProviders.first { $0.id == id }?.title ?? id }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
    }

    private func apply() {
        do {
            if !key.isEmpty { draft.key = key }
            if !inworldKey.isEmpty { try Config.update { $0["inworldApiKey"] = inworldKey } }
            try Ear.save(draft)
            key = ""
            inworldKey = ""
            note = t("Saved. %@ listens now", title(draft.provider))
            isBad = false
        } catch {
            note = t("Not saved: %@", error.localizedDescription)
            isBad = true
        }
    }
}

/// What speaks the answer: the service, and a voice for each of the three kinds, with a way
/// to hear one before saving.
private struct VoiceForm: View {
    @State private var draft = Voice.current
    @State private var slot = Voice.kind
    @State private var inworldKey = ""
    @State private var key = ""
    @State private var note: String?
    @State private var isBad = false
    @State private var isTrying = false
    @State private var player: AVAudioPlayer?
    private let voices = Voice.macVoices

    /// The voice typed or picked for the kind being edited, in the current language.
    private var picked: Binding<String> {
        Binding(
            get: { draft.voices[Lang.code]?[slot] ?? "" },
            set: { draft.voices[Lang.code, default: [:]][slot] = $0.trimmingCharacters(in: .whitespaces) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(speechProviders, id: \.id) { one in
                    Button(t(one.title)) { choose(one.id) }.buttonStyle(ChipStyle(isOn: draft.provider == one.id))
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 8) {
                switch draft.provider {
                case "inworld":
                    FieldRow(t("Key")) { InputField(Config.string("inworldApiKey").isEmpty ? t("Inworld key") : t("saved, a new one goes here"), text: $inworldKey, isSecret: true) }
                    FieldRow(t("Model")) { InputField("inworld-tts-2", text: $draft.model) }
                case "openai":
                    FieldRow(t("Address")) { InputField("https://api.openai.com/v1", text: $draft.base) }
                    FieldRow(t("Key")) { InputField(draft.key.isEmpty ? t("key, if the server asks for one") : t("saved, a new one goes here"), text: $key, isSecret: true) }
                    FieldRow(t("Model")) { InputField(t("name of the speech model"), text: $draft.model) }
                default:
                    EmptyView()
                }
                FieldRow(t("Voice")) {
                    HStack(spacing: 6) {
                        ForEach(voiceKinds, id: \.id) { kind in
                            Button(t(kind.title)) { slot = kind.id }.buttonStyle(ChipStyle(isOn: slot == kind.id))
                        }
                        Spacer(minLength: 0)
                    }
                }
                if draft.provider == "apple" {
                    FieldRow("") {
                        Dropdown(title: voices.first { $0.id == draft.id(for: slot) }?.name ?? t("Voice"),
                                 options: voices.map { ($0.id, $0.name) }, picked: draft.id(for: slot)) { picked.wrappedValue = $0 }
                        Spacer(minLength: 0)
                    }
                    Text(t("Voices of macOS: no key, nothing leaves the Mac. Better ones are added in System Settings, Accessibility, Spoken Content."))
                        .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                } else {
                    FieldRow("") { InputField(draft.defaultId(for: slot), text: picked) }
                    Text(t("Empty means the stock voice shown in grey. Any voice of this service works, a cloned one too. Voices are kept per language. Uncensored speech uses the chosen voice unless it has one of its own."))
                        .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                }
                FieldRow(t("Pace")) {
                    HStack(spacing: 6) {
                        ForEach([0.85, 1.0, 1.15, 1.3], id: \.self) { speed in
                            Button(speed == 1 ? t("Normal") : String(format: "×%.2g", speed)) { draft.speed = speed }
                                .buttonStyle(ChipStyle(isOn: abs(draft.speed - speed) < 0.01))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(14)
            .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            ApplyRow(note: note ?? t("In use: %@", title(Voice.current.provider)), isBad: isBad,
                     extra: (isTrying ? t("Speaking…") : t("Listen"), listen), apply: apply)
        }
    }

    private func title(_ id: String) -> String { t(speechProviders.first { $0.id == id }?.title ?? id) }

    private func choose(_ id: String) {
        guard id != draft.provider else { return }
        let saved = Voice.current
        draft = id == saved.provider ? saved : Voice(provider: id)
        note = nil
        isBad = false
    }

    private var candidate: Voice {
        var voice = draft
        if !key.isEmpty { voice.key = key }
        return voice
    }

    /// Says a phrase with what is in the form now, before anything is saved.
    private func listen() {
        guard !isTrying else { return }
        isTrying = true
        let voice = candidate
        let kind = slot
        let typed = inworldKey
        Task { @MainActor in
            defer { isTrying = false }
            do {
                // A typed Inworld key has to be in place for the request to use it.
                if voice.provider == "inworld", !typed.isEmpty { try Config.update { $0["inworldApiKey"] = typed } }
                let pcm = try await voice.speech(for: t("Hi, I'm tellyou. This is how I will sound."), kind: kind)
                guard !pcm.isEmpty else { throw NSError(domain: "tellyou", code: 29, userInfo: [NSLocalizedDescriptionKey: t("no sound came back")]) }
                player = try AVAudioPlayer(data: Recorder.wav(from: pcm, sampleRate: Int(Voice.sampleRate)))
                player?.play()
                note = t("That is the one. Press Apply to keep it")
                isBad = false
            } catch {
                note = t("Did not play: %@", error.localizedDescription)
                isBad = true
            }
        }
    }

    private func apply() {
        do {
            if !inworldKey.isEmpty { try Config.update { $0["inworldApiKey"] = inworldKey } }
            try Voice.save(candidate)
            key = ""
            inworldKey = ""
            note = t("Saved. %@ speaks now", title(draft.provider))
            isBad = false
        } catch {
            note = t("Not saved: %@", error.localizedDescription)
            isBad = true
        }
    }
}

/// Which model answers: the provider, its key, the model, and for Ollama a download by name.
struct AnswersForm: View {
    @State private var draft = LLM.current
    /// A new key as it is typed. Left empty, the saved one stays.
    @State private var key = ""
    @State private var names: [String] = []
    @State private var query = ""
    @State private var note: String?
    @State private var isBad = false
    @State private var isLoading = false
    @State private var pullName = ""
    @State private var pullShare: Double?
    @State private var pullStatus: String?
    @State private var ollamaRuns = true
    @State private var fast = Config.string("fastModel")
    @State private var effort = LLM.effort

    private var provider: LLM.Provider { LLM.providers.first { $0.id == draft.provider } ?? LLM.providers[0] }
    private var hasKey: Bool { !LLM.key(for: draft.provider).isEmpty }
    private var shown: [String] {
        let typed = draft.model
        let found = names.filter { $0.localizedCaseInsensitiveContains(typed) }
        return typed.isEmpty || names.contains(typed) || found.isEmpty ? names : found
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                FieldRow(t("Provider")) {
                    Dropdown(title: provider.title, options: LLM.providers.map { ($0.id, $0.title) }, picked: draft.provider) { id in
                        if let one = LLM.providers.first(where: { $0.id == id }) { choose(one) }
                    }
                    Spacer(minLength: 0)
                }
                if provider.id == "custom" { FieldRow(t("Address")) { InputField("https://…/v1", text: $draft.base) } }
                if provider.needsKey || provider.id == "custom" {
                    FieldRow(t("Key")) { InputField(hasKey ? t("saved, a new one goes here") : t("API key"), text: $key, isSecret: true) }
                    if !provider.keysPage.isEmpty {
                        Text(t("Get a key at %@. It is kept only in ~/.config/tellyou/config.json.", provider.keysPage))
                            .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if provider.id == "ollama" { ollama }
                FieldRow(t("Model")) {
                    InputField(t("model name"), text: $draft.model)
                    if names.isEmpty {
                        Button(isLoading ? t("Looking…") : t("List")) { Task { await load() } }.buttonStyle(ChipStyle()).disabled(isLoading)
                    } else {
                        // What is typed narrows the list, until it names a model exactly.
                        Dropdown(title: t("List"), options: shown.prefix(60).map { ($0, $0) }, picked: draft.model) { draft.model = $0 }
                    }
                }
                FieldRow(t("Fast")) {
                    InputField(draft.isClaude ? "claude-haiku-5-5" : t("the same one that answers"), text: $fast)
                }
                Text(t("The fast model watches what you do after an answer. It needs speed, not depth."))
                    .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                if draft.isClaude {
                    FieldRow(t("Depth")) {
                        Dropdown(title: t(["low": "Quick", "medium": "Medium", "high": "Deep"][effort] ?? "Quick"),
                                 options: [("low", t("Quick")), ("medium", t("Medium")), ("high", t("Deep"))], picked: effort) { effort = $0 }
                        Spacer(minLength: 0)
                    }
                }
                if !draft.isClaude {
                    Text(t("Web search, apps, the terminal and background jobs work with any model that can call tools. One that cannot still sees the screen and answers."))
                        .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack(spacing: 8) {
                Button(t("Apply"), action: apply).buttonStyle(ChipStyle(isOn: true))
                    .disabled(draft.model.isEmpty && !draft.isClaude).opacity(draft.model.isEmpty && !draft.isClaude ? 0.4 : 1)
                Text(note ?? t("In use: %@", LLM.current.title + (LLM.current.model.isEmpty ? "" : " · " + LLM.current.model)))
                    .font(.system(size: 11.5)).lineLimit(2)
                    .foregroundStyle(isBad ? Color(red: 1, green: 0.62, blue: 0.55) : quiet)
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
        }
        .task {
            // Claude answers with Opus until another one is picked: the list shows that.
            if draft.isClaude, draft.model.isEmpty { draft.model = "claude-opus-5-5" }
            await load()
        }
    }

    private var ollama: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !ollamaRuns {
                Text(t("Ollama is not answering. Install it from ollama.com, start it, then press List."))
                    .font(.system(size: 11.5)).foregroundStyle(Color(red: 1, green: 0.62, blue: 0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                field(t("Download a model, for example gemma3"), text: $pullName)
                Button(pullStatus == nil ? t("Download") : t("Downloading…"), action: pull).buttonStyle(ChipStyle())
                    .disabled(pullName.trimmingCharacters(in: .whitespaces).isEmpty || pullStatus != nil)
            }
            if let pullStatus {
                HStack(spacing: 8) {
                    if let pullShare {
                        ProgressView(value: pullShare).tint(accent).frame(width: 120)
                        Text("\(Int(pullShare * 100)) %").font(.system(size: 11)).monospacedDigit().foregroundStyle(quiet)
                    }
                    Text(pullStatus).font(.system(size: 11)).foregroundStyle(quiet).lineLimit(1)
                }
            }
            Text(t("Pick a model that reads images: otherwise it cannot make out the screen."))
                .font(.system(size: 11)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choose(_ one: LLM.Provider) {
        guard one.id != draft.provider else { return }
        let saved = LLM.current
        draft = one.id == saved.provider ? saved : LLM(provider: one.id, key: LLM.key(for: one.id), model: "", base: one.id == "custom" ? saved.base : "")
        key = ""
        names = []
        query = ""
        note = nil
        isBad = false
        Task { await load() }
    }

    /// The draft with the key that will really be used: the typed one, or the saved one.
    private var candidate: LLM {
        var llm = draft
        llm.key = key.isEmpty ? LLM.key(for: draft.provider) : key
        return llm
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        if draft.provider == "ollama" { ollamaRuns = await Ollama.isRunning() }
        do {
            names = try await candidate.models()
            if note != nil, isBad { note = nil; isBad = false }
        } catch {
            names = []
            // Without a key there is nothing to list yet: that is not worth an error.
            if provider.needsKey, candidate.key.isEmpty { return }
            note = t("Could not get the list: %@", error.localizedDescription)
            isBad = true
        }
    }

    private func pull() {
        let name = pullName.trimmingCharacters(in: .whitespaces)
        pullStatus = t("starting")
        pullShare = nil
        Task { @MainActor in
            do {
                try await Ollama.pull(name) { share, status in
                    pullShare = share
                    pullStatus = status
                }
                draft.model = name
                pullName = ""
                note = t("%@ is downloaded", name)
                isBad = false
            } catch {
                note = t("Download failed: %@", error.localizedDescription)
                isBad = true
            }
            pullStatus = nil
            await load()
        }
    }

    private func apply() {
        do {
            try LLM.save(candidate)
            try Config.update {
                $0["fastModel"] = fast.trimmingCharacters(in: .whitespaces)
                $0["effort"] = effort
            }
            key = ""
            note = t("Saved. %@ answers now", LLM.current.title + (LLM.current.model.isEmpty ? "" : " · " + LLM.current.model))
            isBad = false
        } catch {
            note = t("Not saved: %@", error.localizedDescription)
            isBad = true
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// One value out of a few, shown as the value itself; the rest open in a menu.
struct Dropdown: View {
    let title: String
    let options: [(id: String, title: String)]
    let picked: String
    let pick: (String) -> Void

    init(title: String, options: [(String, String)], picked: String, pick: @escaping (String) -> Void) {
        self.title = title
        self.options = options.map { (id: $0.0, title: $0.1) }
        self.picked = picked
        self.pick = pick
    }

    /// A number of seconds or minutes with a name for each choice.
    init(seconds: Binding<Double>, options: [(Double, String)]) {
        self.init(
            title: options.first { $0.0 == seconds.wrappedValue }?.1 ?? String(Int(seconds.wrappedValue)),
            options: options.map { (String($0.0), $0.1) }, picked: String(seconds.wrappedValue)
        ) { seconds.wrappedValue = Double($0) ?? seconds.wrappedValue }
    }

    var body: some View {
        Menu {
            ForEach(options, id: \.id) { option in
                Button { pick(option.id) } label: {
                    if option.id == picked { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(quiet)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(.white.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
    }
}

/// The key that lets it into the user's apps. Read once at launch, so saving restarts the app.
private struct ComposioKey: View {
    @State private var key = ""
    @State private var problem: String?
    private var hasKey: Bool { !Config.string("composioApiKey").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                InputField(hasKey ? t("Composio key saved. A new one goes here") : t("Composio key: mail, calendar, tasks"), text: $key, isSecret: true)
                Button(t("Save"), action: save).buttonStyle(ChipStyle(isOn: !key.isEmpty)).disabled(key.isEmpty).opacity(key.isEmpty ? 0.4 : 1)
            }
            Text(problem ?? t("Get a key at composio.dev. tellyou restarts after saving. Your own MCP servers are added on the Connections tab."))
                .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(problem == nil ? quiet : Color(red: 1, green: 0.62, blue: 0.55))
        }
        .padding(14)
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func save() {
        do {
            try Config.update { $0["composioApiKey"] = key.trimmingCharacters(in: .whitespacesAndNewlines) }
            relaunchApp()
        } catch {
            problem = t("Not saved: %@", error.localizedDescription)
        }
    }
}

/// Who made it and where the code lives.
private struct About: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        HStack(spacing: 10) {
            if let icon = NSImage(named: "AppIcon") ?? NSApp.applicationIconImage {
                Image(nsImage: icon).resizable().frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("tellyou \(version)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                Text("Alex Gromov · Apache 2.0").font(.system(size: 11)).foregroundStyle(quiet)
            }
            Spacer(minLength: 0)
            link("GitHub", "https://github.com/webgromov/tellyou")
            link("gromov.live", "https://gromov.live")
        }
        .padding(.leading, 4)
    }

    private func link(_ title: String, _ address: String) -> some View {
        Button(title) { if let url = URL(string: address) { NSWorkspace.shared.open(url) } }.buttonStyle(ChipStyle())
    }
}

/// What it keeps from one session to the next: look, remove a line, wipe it all.
private struct MemoryPage: View {
    @ObservedObject var model: NotchModel
    @State private var memories: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(t("Memory")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                if !memories.isEmpty { Text("\(memories.count)").font(.system(size: 13)).monospacedDigit().foregroundStyle(quiet) }
                Spacer(minLength: 0)
                if !memories.isEmpty {
                    Button(t("Clear all")) {
                        Memory.clear()
                        withAnimation(.easeOut(duration: 0.2)) { memories = [] }
                    }
                    .buttonStyle(ChipStyle())
                }
            }
            .frame(height: 28)
            .padding(.leading, 4)

            if memories.isEmpty {
                Text(t("Nothing yet. Say “remember that…” and it stays between sessions. It writes down its own mistakes here too."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(quiet)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                // A short list is as tall as its lines; a long one scrolls.
                let lines = VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(memories.enumerated()), id: \.element) { index, line in
                            if index > 0 { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
                            HStack(alignment: .top, spacing: 10) {
                                Text(line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.86))
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                                RowButton(icon: "xmark", hint: t("Forget")) {
                                    Memory.forget(line)
                                    withAnimation(.easeOut(duration: 0.2)) { memories.removeAll { $0 == line } }
                                }
                            }
                            .padding(.vertical, 11)
                        }
                }
                .padding(.horizontal, 14)
                Group {
                    if memories.count > 5 {
                        ScrollView { lines }.frame(height: 300).scrollIndicators(.never)
                    } else {
                        lines
                    }
                }
                .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .onChange(of: model.isExpanded, initial: true) { _, isOpen in if isOpen { memories = Memory.lines } }
    }
}

/// An app's mark on a light tile, the same in the catalogue and in the list of accounts.
private struct AppLogo: View {
    let app: Composio.App
    var size: CGFloat = 28
    @State private var logo: NSImage?
    private static var cache: [URL: NSImage] = [:]

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous).fill(.white.opacity(0.94))
            if let logo {
                Image(nsImage: logo).resizable().scaledToFit().padding(size * 0.18)
            } else {
                Text(app.name.prefix(1)).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.black.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .task(id: app.logo) {
            guard let url = app.logo else { return }
            if let known = Self.cache[url] { logo = known; return }
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return }
            Self.cache[url] = image
            logo = image
        }
    }
}

/// One app in the catalogue: its mark, its name and whether the user has signed in.
private struct AppTile: View {
    let app: Composio.App
    let count: Int
    let isBusy: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppLogo(app: app)
                Text(app.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
                Spacer(minLength: 0)
                if isBusy {
                    ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 18, height: 18)
                } else if count > 0 {
                    HStack(spacing: 3) {
                        if count > 1 { Text("\(count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(accent) }
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(accent)
                    }
                } else {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(isHovered ? 0.9 : 0.4))
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 46)
            .background(Color(white: isHovered ? 0.16 : 0.115), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .help(count > 0 ? t("%@: add another account", app.name) : t("Connect %@", app.name))
    }
}

/// What the companion can reach into: the user's accounts in apps, the catalogue of apps to
/// sign in to, and the user's own MCP connectors.
private struct ConnectionsPage: View {
    @ObservedObject var model: NotchModel
    @State private var connections: [Connection] = []
    @State private var health: [String: Connections.Health] = [:]
    @State private var isAdding = false
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var notice: String?
    /// The popular twelve first, then the catalogue as far as it has been read.
    @State private var apps: [Composio.App] = []
    @State private var more: [Composio.App] = []
    @State private var found: [Composio.App]?
    @State private var cursor: String?
    @State private var reachedEnd = false
    @State private var page = 0
    @State private var query = ""
    @State private var accounts: [Composio.Account] = []
    /// Apps the user is signed in to that the catalogue pages read so far do not hold.
    @State private var extra: [String: Composio.App] = [:]
    @State private var showsMine = false
    /// The app whose sign-in link is being asked for.
    @State private var busy: String?
    @State private var labelling: String?
    @State private var labelDraft = ""
    @FocusState private var isLabelling: Bool
    private let perPage = 12

    private var all: [Composio.App] { found ?? (apps + more) }
    private var shown: [Composio.App] { Array(all.dropFirst(page * perPage).prefix(perPage)) }
    private var hasNext: Bool { !all.isEmpty && (all.count > (page + 1) * perPage || (found == nil && !reachedEnd)) }
    /// Apps with at least one account, in the order they were first connected.
    private var mine: [String] {
        var seen: [String] = []
        for account in accounts where !seen.contains(account.app) { seen.append(account.app) }
        return seen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Connections")).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                .frame(height: 28).padding(.leading, 4)

            HStack(spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(quiet)
                    TextField(t("Find an app"), text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .onExitCommand { if query.isEmpty { model.onDismiss() } else { query = "" } }
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(t("Custom connector")) { withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { isAdding.toggle() } }
                    .buttonStyle(ChipStyle(isOn: !isAdding))
            }

            if isAdding { form }

            if model.apps == nil {
                ComposioKey()
            } else {
                HStack(spacing: 6) {
                    Button(mine.isEmpty && connections.isEmpty ? t("Mine") : t("Mine") + " · \(mine.count + connections.count)") { show(mine: true) }
                        .buttonStyle(ChipStyle(isOn: showsMine))
                    Button(t("Catalog")) { show(mine: false) }.buttonStyle(ChipStyle(isOn: !showsMine))
                    Spacer(minLength: 0)
                    if !showsMine {
                        RowButton(icon: "chevron.left", hint: t("Back")) { turn(to: page - 1) }
                            .disabled(page == 0).opacity(page == 0 ? 0.3 : 1)
                        Text("\(page + 1)")
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.white.opacity(0.86))
                            .contentTransition(.numericText(value: Double(page)))
                            .frame(minWidth: 16)
                        RowButton(icon: "chevron.right", hint: t("Continue")) { turn(to: page + 1) }
                            .disabled(!hasNext).opacity(hasNext ? 1 : 0.3)
                    }
                }

                if showsMine {
                    mineList
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                        ForEach(shown) { app in
                            AppTile(app: app, count: accounts.filter { $0.app == app.id }.count, isBusy: busy == app.id) { signIn(app.id) }
                        }
                    }
                    // Six rows always, so the panel keeps its height on a short last page.
                    .frame(height: 306, alignment: .top)
                    .overlay {
                        if found?.isEmpty == true {
                            Text(t("Nothing found for “%@”", query)).font(.system(size: 12.5)).foregroundStyle(quiet)
                        }
                    }
                    .id(page)
                    .transition(.blurReplace)
                }
                if let notice {
                    Text(notice).font(.system(size: 11.5)).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 4)
                }
            }
        }
        .onChange(of: model.isExpanded, initial: true) { _, isOpen in
            if isOpen {
                connections = Connections.all
                // What is already known is shown at once: the page does not start on the
                // catalogue and jump to the accounts a moment later.
                if accounts.isEmpty, let composio = model.apps {
                    accounts = composio.knownAccounts
                    if apps.isEmpty { apps = composio.knownApps }
                    showsMine = !accounts.isEmpty
                }
                Task { await load(first: true) }
            } else {
                isAdding = false
                labelling = nil
            }
        }
        // What is typed is looked up once the typing pauses.
        .task(id: query) {
            let words = query.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { found = nil; page = 0; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let result = try? await model.apps?.search(words) else { return }
            showsMine = false
            page = 0
            found = result
        }
    }

    // MARK: The user's accounts

    @ViewBuilder private var mineList: some View {
        if mine.isEmpty && connections.isEmpty {
            Text(t("Nothing is connected yet. Pick an app in the catalog - sign-in opens in the browser."))
                .font(.system(size: 12.5)).foregroundStyle(quiet).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            let list = VStack(spacing: 8) {
                ForEach(mine, id: \.self) { slug in card(for: slug) }
                if !connections.isEmpty { connectors }
            }
            // A long list scrolls inside the panel instead of growing past the screen.
            if mine.count * 104 + accounts.count * 50 + connections.count * 50 > 400 {
                ScrollView { list }.scrollIndicators(.never).frame(height: 400)
            } else {
                list
            }
        }
    }

    private func card(for slug: String) -> some View {
        let app = (apps + more + (found ?? [])).first { $0.id == slug } ?? extra[slug]
            ?? Composio.App(id: slug, name: slug.capitalized, logo: nil, isConnected: true)
        let own = accounts.filter { $0.app == slug }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AppLogo(app: app)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.95))
                    HStack(spacing: 5) {
                        Circle().fill(Color(red: 0.35, green: 0.85, blue: 0.5)).frame(width: 5, height: 5)
                        Text(own.count == 1 ? t("Connected") : t("Connected · accounts: %@", String(own.count)))
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(Color(red: 0.45, green: 0.86, blue: 0.58))
                    }
                }
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                ForEach(own) { account in
                    row(for: account)
                    Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.leading, 44)
                }
                Button { signIn(slug) } label: {
                    HStack(spacing: 10) {
                        Group {
                            if busy == slug {
                                ProgressView().controlSize(.small).scaleEffect(0.6)
                            } else {
                                Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(quiet)
                            }
                        }
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        Text(t("Add another %@ account", app.name)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 42)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(12)
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func row(for account: Composio.Account) -> some View {
        HStack(spacing: 10) {
            Text(account.address.prefix(1).uppercased())
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                .frame(width: 24, height: 24)
                .background(accent.opacity(0.45), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.address).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1).truncationMode(.middle)
                    if labelling == account.id {
                        TextField(t("Work, personal…"), text: $labelDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .focused($isLabelling)
                            .frame(width: 96)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(.white.opacity(0.1), in: Capsule())
                            .onSubmit { saveLabel(account) }
                            .onExitCommand { labelling = nil }
                    } else {
                        Button {
                            labelDraft = account.label
                            labelling = account.id
                            isLabelling = true
                        } label: {
                            Text(account.label.isEmpty ? t("label") : account.label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(account.label.isEmpty ? .white.opacity(0.4) : Color(red: 0.8, green: 0.7, blue: 1))
                                .padding(.horizontal, 7)
                                .frame(height: 18)
                                .background(account.label.isEmpty ? Color.white.opacity(0.06) : accent.opacity(0.22), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(t("A label to tell accounts apart: “check my work mail”"))
                    }
                }
                if let since = account.since {
                    Text(t("since %@", since.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: Lang.locale)))))
                        .font(.system(size: 10.5)).foregroundStyle(quiet)
                }
            }
            Spacer(minLength: 0)
            Button(t("Disconnect")) { disconnect(account) }.buttonStyle(ChipStyle())
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
    }

    /// The user's own MCP servers, each with what the server said to a real request.
    private var connectors: some View {
        VStack(spacing: 0) {
            ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                if index > 0 { Rectangle().fill(.white.opacity(0.06)).frame(height: 1).padding(.leading, 14) }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection.name).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.92))
                        Text(status(of: connection)).font(.system(size: 11)).foregroundStyle(
                            health[connection.id] == .rejected || health[connection.id] == .silent
                                ? Color(red: 1, green: 0.62, blue: 0.55) : quiet)
                    }
                    Spacer(minLength: 0)
                    Switch(title: connection.name, isOn: Binding(
                        get: { connection.isOn },
                        set: { isOn in
                            connections[index].isOn = isOn
                            Connections.save(connections)
                        }
                    ))
                    RowButton(icon: "trash", hint: t("Remove")) {
                        withAnimation(.easeOut(duration: 0.2)) { connections.remove(at: index) }
                        Connections.save(connections)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 50)
            }
        }
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func status(of connection: Connection) -> String {
        let host = URL(string: connection.url)?.host ?? connection.url
        switch health[connection.id] {
        case .checking: return host + " · " + t("checking…")
        case .ok: return host + " · " + t("responding")
        case .rejected: return host + " · " + t("token rejected")
        case .silent: return host + " · " + t("not responding")
        case nil: return host
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            field(t("Name, for example My CRM"), text: $name)
            field(t("MCP server address, https://…"), text: $url)
            SecureField(t("Token, if the server asks for one"), text: $token)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let problem { Text(problem).font(.system(size: 11.5)).foregroundStyle(Color(red: 1, green: 0.62, blue: 0.55)) }
            HStack(spacing: 6) {
                Button(t("Connect"), action: add).buttonStyle(ChipStyle(isOn: true)).disabled(!canAdd).opacity(canAdd ? 1 : 0.4)
                Button(t("Cancel")) { withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { isAdding = false } }
                    .buttonStyle(ChipStyle())
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var canAdd: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && problem == nil && !url.isEmpty }

    /// What is wrong with the form as it stands, in words; nil when it can be saved.
    private var problem: String? {
        let address = url.trimmingCharacters(in: .whitespaces)
        if !address.isEmpty, !address.hasPrefix("https://") { return t("The address must start with https://") }
        let id = Connections.identifier(for: name)
        if !name.isEmpty, connections.contains(where: { Connections.identifier(for: $0.name) == id }) {
            return t("A connection with this name already exists")
        }
        return nil
    }

    // MARK: Doing

    private func show(mine: Bool) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { showsMine = mine }
        if mine { query = "" }
    }

    /// Turns the page; reads the next stretch of the catalogue first when the page is past it.
    private func turn(to next: Int) {
        guard next >= 0, let composio = model.apps else { return }
        Task { @MainActor in
            while found == nil, all.count < (next + 1) * perPage, !reachedEnd {
                guard let stretch = try? await composio.catalogue(after: cursor) else { break }
                more += stretch.apps.filter { app in !more.contains { $0.id == app.id } }
                cursor = stretch.next
                reachedEnd = stretch.next == nil
            }
            guard all.count > next * perPage else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.9)) { page = next }
        }
    }

    /// Reads the accounts and, the first time, the popular apps; then checks the user's own servers.
    @MainActor private func load(first: Bool = false) async {
        guard let composio = model.apps else { return }
        if apps.isEmpty, let popular = try? await composio.apps() { apps = popular }
        if let signed = try? await composio.accounts() {
            withAnimation(.easeOut(duration: 0.2)) { accounts = signed }
            for slug in mine where extra[slug] == nil && !(apps + more).contains(where: { $0.id == slug }) {
                extra[slug] = try? await composio.app(slug)
            }
        }
        guard first else { return }
        for connection in connections where health[connection.id] == nil {
            health[connection.id] = .checking
            health[connection.id] = await Connections.check(connection)
        }
    }

    /// Opens the app's sign-in page in the browser, then watches for the sign-in to land.
    private func signIn(_ app: String) {
        guard let composio = model.apps, busy == nil else { return }
        let before = accounts.filter { $0.app == app }.count
        busy = app
        notice = t("Asking for a sign-in link…")
        Task { @MainActor in
            do {
                let link = try await composio.link(toolkit: app)
                log("composio: opening the sign-in page for \(app)")
                NSWorkspace.shared.open(link)
                notice = t("Sign-in is open in the browser. Sign in there and the account shows up here.")
            } catch {
                log("composio: no sign-in link for \(app): \(error.localizedDescription)")
                notice = error.localizedDescription
                busy = nil
                return
            }
            busy = nil
            // The sign-in happens in the browser: look again for a couple of minutes.
            for _ in 0..<40 where accounts.filter({ $0.app == app }).count == before {
                try? await Task.sleep(for: .seconds(3))
                await load()
            }
            if accounts.filter({ $0.app == app }).count > before { notice = nil }
        }
    }

    private func disconnect(_ account: Composio.Account) {
        guard let composio = model.apps else { return }
        Task { @MainActor in
            do {
                try await composio.disconnect(account)
                withAnimation(.easeOut(duration: 0.2)) { accounts.removeAll { $0.id == account.id } }
                notice = t("Disconnected %@.", account.address)
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func saveLabel(_ account: Composio.Account) {
        guard let composio = model.apps else { return }
        let label = labelDraft.trimmingCharacters(in: .whitespaces)
        labelling = nil
        Task { @MainActor in
            do {
                try await composio.label(account, label)
                if let index = accounts.firstIndex(where: { $0.id == account.id }) { accounts[index].label = label }
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    private func add() {
        let secret = token.trimmingCharacters(in: .whitespaces)
        let connection = Connection(
            name: name.trimmingCharacters(in: .whitespaces), url: url.trimmingCharacters(in: .whitespaces),
            token: secret.isEmpty ? nil : secret)
        connections.append(connection)
        Connections.save(connections)
        (name, url, token) = ("", "", "")
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
            isAdding = false
            showsMine = true
        }
        // The server is asked for real: a saved token proves nothing.
        Task { @MainActor in
            health[connection.id] = .checking
            health[connection.id] = await Connections.check(connection)
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
