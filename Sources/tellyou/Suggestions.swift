import AppKit
import SwiftUI

private let accent = Color(red: 0.64, green: 0.44, blue: 1.0)
private let chipHeight: CGFloat = 28
private let spacing: CGFloat = 8
/// Room round the row for the shadow and the hover lift.
private let margin: CGFloat = 18
private let chipFont = NSFont.systemFont(ofSize: 12, weight: .medium)

final class SuggestionModel: ObservableObject {
    @Published var questions: [String] = []
    @Published var widths: [CGFloat] = []
    /// Chip under the pointer; -1 is the close button.
    @Published var hovered: Int?
    var onAsk: (String) -> Void = { _ in }
    var onClose: () -> Void = {}
}

/// What to ask or do next: a row of small glass chips hanging just under the notch.
final class SuggestionPanel {
    let model = SuggestionModel()
    private let panel: NSPanel
    private var token = 0
    private var hoverTimer: Timer?

    init() {
        panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: SuggestionRow(model: model))
        model.onClose = { [weak self] in self?.show([]) }
    }

    /// An empty list hides the chips. Ignored chips leave on their own.
    func show(_ questions: [String]) {
        token += 1
        let token = token
        hoverTimer?.invalidate()
        guard !questions.isEmpty else {
            panel.orderOut(nil)
            model.questions = []
            return
        }

        let widths = questions.map { question in
            min(240, ceil((question as NSString).size(withAttributes: [.font: chipFont]).width) + 46)
        }
        model.questions = questions
        model.widths = widths
        model.hovered = nil

        let width = widths.reduce(0, +) + spacing * CGFloat(questions.count) + chipHeight + margin * 2
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main!
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, 25) - 8
        panel.setFrame(
            NSRect(x: screen.frame.midX - width / 2, y: top - chipHeight - margin, width: width, height: chipHeight + margin * 2),
            display: true
        )
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            panel.animator().alphaValue = 1
        }

        // The panel never becomes key, so the chip under the pointer is tracked by hand.
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            var hovered: Int?
            if self.panel.frame.insetBy(dx: margin, dy: margin).contains(mouse) {
                var x = mouse.x - self.panel.frame.minX - margin
                hovered = -1
                for (index, width) in self.model.widths.enumerated() {
                    if x < width + spacing {
                        hovered = index
                        break
                    }
                    x -= width + spacing
                }
            }
            if hovered != self.model.hovered { self.model.hovered = hovered }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
            guard let self, self.token == token else { return }
            if self.model.hovered == nil { self.show([]) }
        }
    }
}

private struct SuggestionRow: View {
    @ObservedObject var model: SuggestionModel

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(Array(model.questions.enumerated()), id: \.offset) { index, question in
                let isHovered = model.hovered == index
                let isAction = !question.hasSuffix("?")
                Button { model.onAsk(question) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isAction ? "cursorarrow.click.2" : "sparkle")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(accent)
                        Text(question)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(isHovered ? 1 : 0.92))
                            .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                            .lineLimit(1)
                    }
                    .frame(width: model.widths[index], height: chipHeight)
                    .glass(radius: chipHeight / 2, tint: isHovered ? accent.opacity(0.3) : .clear, strength: 0.45)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .scaleEffect(isHovered ? 1.04 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: isHovered)
            }
            Button { model.onClose() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.white.opacity(model.hovered == -1 ? 1 : 0.6))
                    .frame(width: chipHeight, height: chipHeight)
                    .glass(radius: chipHeight / 2, strength: 0.45)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(margin)
    }
}
