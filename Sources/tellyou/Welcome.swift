import AppKit
import SwiftUI

private let accent = Color(red: 0.64, green: 0.44, blue: 1.0)
private let tile = Color(white: 0.115)
private let quiet = Color.white.opacity(0.56)

/// The opening: the mark puts itself together in the middle of the screen and flies up into
/// the notch, where the app lives. The first time, it stays for a short setup on the way.
@MainActor
final class Welcome {
    private var window: KeyPanel?
    private let model = WelcomeModel()

    func show(setup: Bool, permissions: Permissions, done: @escaping (_ openPanel: Bool) -> Void) {
        guard window == nil, let screen = NSScreen.main else { return }
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        model.setup = setup
        model.step = setup ? min(UserDefaults.standard.integer(forKey: "welcomeStep"), 3) : 0
        model.stage = .hidden
        model.onSetup = { [weak panel] in
            // The setup takes clicks and typing, and must not sit on top of System Settings.
            panel?.ignoresMouseEvents = false
            panel?.level = .normal
            panel?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        model.onDone = { [weak self] finished in
            if finished {
                UserDefaults.standard.set(true, forKey: "onboarded")
                UserDefaults.standard.removeObject(forKey: "welcomeStep")
            }
            self?.window?.orderOut(nil)
            self?.window = nil
            done(finished && setup)
        }
        let view = NSHostingView(rootView: WelcomeView(model: model, permissions: permissions))
        view.safeAreaRegions = []
        view.sizingOptions = []
        panel.contentView = view
        // One point narrower than the screen: a window that covers it all hides the other
        // windows in Mission Control's desktops.
        var frame = screen.frame
        frame.size.width -= 1
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        window = panel
        model.play()
    }
}

@MainActor
final class WelcomeModel: ObservableObject {
    enum Stage { case hidden, card, arrow, voice, name, setup, leaving }

    @Published var stage = Stage.hidden
    @Published var step = 0 { didSet { UserDefaults.standard.set(step, forKey: "welcomeStep") } }
    @Published var ripples = false
    var setup = false
    var onSetup: () -> Void = {}
    var onDone: (_ finished: Bool) -> Void = { _ in }

    func reached(_ wanted: Stage) -> Bool { order(stage) >= order(wanted) }

    private func order(_ stage: Stage) -> Int {
        [.hidden, .card, .arrow, .voice, .name, .setup, .leaving].firstIndex(of: stage) ?? 0
    }

    func play() {
        Task { @MainActor in
            // With motion reduced in the system the mark simply appears.
            let isCalm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * (isCalm ? 0.2 : 1) * 1e9)) }
            await wait(0.15)
            withAnimation(.spring(response: 0.55, dampingFraction: 0.72)) { stage = .card }
            await wait(0.3)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) { stage = .arrow }
            await wait(0.32)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { stage = .voice }
            withAnimation(.easeOut(duration: 1.5)) { ripples = true }
            await wait(0.4)
            withAnimation(.easeOut(duration: 0.5)) { stage = .name }
            await wait(setup ? 0.9 : 1.1)
            if setup {
                onSetup()
                withAnimation(.spring(response: 0.6, dampingFraction: 0.84)) { stage = .setup }
            } else {
                leave(finished: true)
            }
        }
    }

    func leave(finished: Bool) {
        withAnimation(.timingCurve(0.55, 0, 0.9, 0.35, duration: 0.5)) { stage = .leaving }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 560_000_000)
            onDone(finished)
        }
    }
}

/// The mark, in parts that move on their own: the tile, the arrow, the voice.
struct LogoMark: View {
    /// 0: the arrow is still on its way; 1: it has landed.
    var arrow: Double
    /// 0: no voice yet; 1: the dot and both arcs are there.
    var voice: Double

    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width / 100
            ZStack {
                RoundedRectangle(cornerRadius: 23 * s, style: .continuous)
                    .fill(Color(red: 0.055, green: 0.047, blue: 0.078))
                    .overlay(RoundedRectangle(cornerRadius: 23 * s, style: .continuous).strokeBorder(.white.opacity(0.08), lineWidth: 1))
                Circle().fill(accent.opacity(0.28)).frame(width: 27 * s, height: 27 * s)
                    .scaleEffect(voice).position(x: 58 * s, y: 42 * s)
                Circle().fill(accent).frame(width: 16 * s, height: 16 * s)
                    .scaleEffect(voice).position(x: 58 * s, y: 42 * s)
                arc(radius: 18 * s, scale: s).trim(from: 0, to: min(voice * 1.6, 1))
                    .stroke(accent, style: StrokeStyle(lineWidth: 4.2 * s, lineCap: .round))
                arc(radius: 26 * s, scale: s).trim(from: 0, to: max(0, min(voice * 1.6 - 0.6, 1)))
                    .stroke(accent.opacity(0.65), style: StrokeStyle(lineWidth: 4.2 * s, lineCap: .round))
                Path { path in
                    path.move(to: CGPoint(x: 49 * s, y: 51 * s))
                    path.addLine(to: CGPoint(x: 15 * s, y: 62 * s))
                    path.addLine(to: CGPoint(x: 33 * s, y: 69 * s))
                    path.addLine(to: CGPoint(x: 40 * s, y: 87 * s))
                    path.closeSubpath()
                }
                .fill(.white)
                .overlay(
                    Path { path in
                        path.move(to: CGPoint(x: 49 * s, y: 51 * s))
                        path.addLine(to: CGPoint(x: 15 * s, y: 62 * s))
                        path.addLine(to: CGPoint(x: 33 * s, y: 69 * s))
                        path.addLine(to: CGPoint(x: 40 * s, y: 87 * s))
                        path.closeSubpath()
                    }
                    .stroke(.white, style: StrokeStyle(lineWidth: 3.5 * s, lineJoin: .round))
                )
                // It comes from the corner it points away from, the way a pointer is moved.
                .offset(x: -(1 - arrow) * 70 * s, y: (1 - arrow) * 70 * s)
                .opacity(min(arrow * 2, 1))
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func arc(radius: CGFloat, scale s: CGFloat) -> Path {
        Path { path in
            path.addArc(center: CGPoint(x: 58 * s, y: 42 * s), radius: radius,
                        startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: WelcomeModel
    @ObservedObject var permissions: Permissions
    @AppStorage("language") private var language = Lang.code

    private let markSize: CGFloat = 132
    private let cardSize = CGSize(width: 640, height: 560)

    var body: some View {
        GeometryReader { proxy in
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2 - 20)
            let isSetup = model.stage == .setup
            let isLeaving = model.stage == .leaving
            // Where the mark is: the middle, then the corner of the setup card, then the notch.
            let place: CGPoint = isLeaving ? CGPoint(x: proxy.size.width / 2, y: 14)
                : isSetup ? CGPoint(x: center.x - cardSize.width / 2 + 54, y: center.y - cardSize.height / 2 + 50) : center
            let scale: CGFloat = isLeaving ? 0.1 : isSetup ? 0.36 : model.reached(.card) ? 1 : 0.55

            ZStack {
                // The screen steps back while there is something to read and press.
                Color.black.opacity(isSetup ? 0.55 : 0).ignoresSafeArea()

                // A glow of its own colour, so the mark reads on any wallpaper.
                Circle()
                    .fill(RadialGradient(colors: [accent.opacity(0.42), accent.opacity(0.12), .clear], center: .center, startRadius: 0, endRadius: 280))
                    .frame(width: 560, height: 560)
                    .scaleEffect(model.reached(.card) ? 1 : 0.3)
                    .opacity(model.reached(.card) && !isSetup && !isLeaving ? 1 : 0)
                    .position(center)
                    .blur(radius: 20)

                // The voice goes out: rings from the dot, once.
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .strokeBorder(accent.opacity(0.55), lineWidth: 1.5)
                        .frame(width: 60, height: 60)
                        .scaleEffect(model.ripples ? 4.5 + CGFloat(index) * 2.2 : 0.4)
                        .opacity(model.ripples ? 0 : (model.reached(.voice) ? 0.9 : 0))
                        .position(x: center.x + 0.08 * markSize, y: center.y - 0.08 * markSize)
                        .animation(.easeOut(duration: 1.3).delay(Double(index) * 0.16), value: model.ripples)
                }

                if isSetup {
                    SetupCard(model: model, permissions: permissions)
                        .frame(width: cardSize.width, height: cardSize.height)
                        .position(center)
                        .transition(.scale(scale: 0.86).combined(with: .opacity))
                        .id(language)
                }

                Text("tellyou")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .tracking(-0.4)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 4)
                    .blur(radius: model.stage == .name ? 0 : 10)
                    .opacity(model.stage == .name ? 1 : 0)
                    .offset(y: model.stage == .name ? 0 : 10)
                    .position(x: center.x, y: center.y + markSize / 2 + 40)

                LogoMark(arrow: model.reached(.arrow) ? 1 : 0, voice: model.reached(.voice) ? 1 : 0)
                    .frame(width: markSize, height: markSize)
                    .shadow(color: .black.opacity(isSetup ? 0 : 0.45), radius: 30, y: 16)
                    .scaleEffect(scale)
                    .blur(radius: model.reached(.card) ? 0 : 14)
                    .opacity(model.reached(.card) && !isLeaving ? 1 : 0)
                    .position(place)
            }
        }
        .ignoresSafeArea()
    }
}

/// The four steps of the first run, in one card.
private struct SetupCard: View {
    @ObservedObject var model: WelcomeModel
    @ObservedObject var permissions: Permissions
    @AppStorage("language") private var language = Lang.code
    @State private var isForward = true
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Spacer().frame(width: 58)
                Text("tellyou").font(.system(size: 17, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { index in
                        Capsule().fill(index == model.step ? accent : .white.opacity(0.16))
                            .frame(width: index == model.step ? 22 : 7, height: 7)
                    }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.step)
                .accessibilityLabel(t("Step %@ of 4", String(model.step + 1)))
            }
            .frame(height: 48)
            .padding(.top, 26)

            ZStack(alignment: .topLeading) {
                switch model.step {
                case 0: hello
                case 1: access
                case 2: engine
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 22)
            .transition(.asymmetric(
                insertion: .offset(x: isForward ? 40 : -40).combined(with: .opacity),
                removal: .offset(x: isForward ? -40 : 40).combined(with: .opacity)))
            .id(model.step)

            HStack(spacing: 8) {
                if model.step > 0 { Button(t("Back")) { go(-1) }.buttonStyle(ChipStyle()) }
                Spacer()
                if model.step < 3 {
                    Button(t("Skip")) { model.leave(finished: true) }.buttonStyle(.plain)
                        .font(.system(size: 12.5)).foregroundStyle(quiet).padding(.trailing, 8)
                    Button(t("Continue")) { go(1) }.buttonStyle(ChipStyle(isOn: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button(t("Start")) { model.leave(finished: true) }.buttonStyle(ChipStyle(isOn: true)).keyboardShortcut(.defaultAction)
                }
            }
            .padding(.bottom, 26)
        }
        .padding(.horizontal, 30)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous).fill(.black)
                .overlay(
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(RadialGradient(colors: [accent.opacity(0.22), .clear], center: .bottom, startRadius: 0, endRadius: 420))
                )
                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.09), lineWidth: 1))
                .shadow(color: .black.opacity(0.6), radius: 60, y: 30)
        )
        .onReceive(refresh) { _ in if model.step == 1 { permissions.refresh() } }
    }

    private func go(_ by: Int) {
        isForward = by > 0
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) { model.step += by }
    }

    private func title(_ text: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(body).font(.system(size: 14)).foregroundStyle(.white.opacity(0.66)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 500, alignment: .leading)
    }

    private var hello: some View {
        VStack(alignment: .leading, spacing: 26) {
            title(t("Ask your Mac out loud"),
                  t("tellyou sees your screen, answers by voice and shows you where to click. Three short steps and it is ready."))
            VStack(spacing: 0) {
                point("mic.fill", t("Hold two keys and ask, or just say its name"))
                point("eye.fill", t("It looks at what is on your screen right now"))
                point("cursorarrow.rays", t("It points at the button, or presses it for you"))
            }
            .padding(.horizontal, 16)
            .background(tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            HStack(spacing: 12) {
                Text(t("Language")).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                Dropdown(title: Lang.all.first { $0.code == Lang.code }!.name, options: Lang.all.map { ($0.code, $0.name) }, picked: Lang.code) { language = $0 }
            }
        }
    }

    private func point(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(accent).frame(width: 24)
            Text(text).font(.system(size: 14)).foregroundStyle(.white.opacity(0.92))
            Spacer(minLength: 0)
        }
        .frame(height: 48)
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: 24) {
            title(t("Let it hear and see"),
                  t("macOS asks before any app may listen, look at the screen or press keys. You can take each one back in System Settings."))
            VStack(spacing: 0) {
                grant("mic.fill", t("Microphone"), t("to hear the question"), permissions.microphone, permissions.requestMicrophone)
                Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
                grant("rectangle.dashed.badge.record", t("Screen Recording"), t("to see the screen, restart after granting"), permissions.screenRecording, permissions.requestScreenRecording)
                Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
                grant("keyboard.fill", t("Accessibility"), t("to catch keys and clicks"), permissions.accessibility, permissions.requestAccessibility)
            }
            .padding(.horizontal, 16)
            .background(tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func grant(_ icon: String, _ name: String, _ why: String, _ isGranted: Bool, _ ask: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(accent).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.95))
                Text(why).font(.system(size: 12)).foregroundStyle(quiet)
            }
            Spacer(minLength: 0)
            if isGranted {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 20))
                    .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
                    .accessibilityLabel(t("on"))
            } else {
                Button(t("Grant"), action: ask).buttonStyle(ChipStyle(isOn: true))
            }
        }
        .frame(height: 62)
        .animation(.spring(response: 0.4, dampingFraction: 0.6), value: isGranted)
    }

    private var engine: some View {
        VStack(alignment: .leading, spacing: 16) {
            title(t("Choose who answers"),
                  t("Any model that reads images. Paste a key, or pick Ollama to run one on this Mac with no key at all."))
            AnswersForm()
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 24) {
            title(t("Hold ⌃⌥ and ask"), t("Try “what is on my screen?”. Let go of the keys when you are done speaking."))
            HoldDemo()
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .background(tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                hint("waveform", t("Or say “tellyou, …” with your hands off the keyboard"))
                hint("keyboard", t("Or press ⌃ twice and type"))
                hint("escape", t("esc stops it at any moment"))
            }
        }
    }

    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(quiet).frame(width: 20)
            Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
        }
    }
}

/// Two keys go down, the voice rises, the keys come up: the one gesture to remember.
private struct HoldDemo: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.2)
            // Down from 0.5 s to 2.4 s, with soft edges.
            let held = max(0, min(1, (time - 0.5) / 0.18)) * max(0, min(1, (2.4 - time) / 0.18))
            HStack(spacing: 28) {
                HStack(spacing: 8) {
                    key("⌃", held)
                    key("⌥", held)
                }
                HStack(spacing: 4) {
                    ForEach(0..<18, id: \.self) { index in
                        let wave = (sin(time * 9 + Double(index) * 0.9) + sin(time * 5.3 + Double(index) * 1.7)) / 2
                        Capsule()
                            .fill(accent.opacity(0.35 + 0.65 * held))
                            .frame(width: 4, height: 6 + 46 * held * abs(wave))
                    }
                }
                .frame(height: 60)
            }
        }
        .accessibilityHidden(true)
    }

    private func key(_ sign: String, _ held: Double) -> some View {
        Text(sign)
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(white: 0.2 + 0.1 * held))
                    .shadow(color: .black.opacity(0.55), radius: 5, y: 5 * (1 - held))
            )
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(accent.opacity(held), lineWidth: 1.5))
            .offset(y: 4 * held)
    }
}
