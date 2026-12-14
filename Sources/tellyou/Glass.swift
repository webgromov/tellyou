import AppKit
import SwiftUI

/// Frosted glass that blurs whatever is behind the window, so panels sit on the user's app
/// without hiding it.
struct GlassBackground: NSViewRepresentable {
    var radius: CGFloat = 0
    /// A stretchable shape for glass that is not a rounded rectangle.
    var mask: NSImage?

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .vibrantDark)
        view.maskImage = mask ?? Self.mask(radius: radius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    /// The blur is drawn by the window server, so it is shaped with a stretchable mask.
    private static func mask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

extension View {
    /// Light frosted glass: the app behind shows through blurred, a soft sheen falls from the
    /// top and a bright hairline runs round the rim.
    func glass(radius: CGFloat, tint: Color = .clear, strength: Double = 1) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            ZStack {
                GlassBackground(radius: radius).opacity(strength)
                shape.fill(LinearGradient(
                    colors: [.white.opacity(0.2 * strength), .white.opacity(0.07 * strength), .white.opacity(0.11 * strength)],
                    startPoint: .top, endPoint: .bottom
                ))
                shape.fill(tint)
            }
        }
        .overlay(shape.strokeBorder(
            LinearGradient(
                colors: [.white.opacity(0.75), .white.opacity(0.16), .white.opacity(0.4)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ),
            lineWidth: 1
        ))
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
    }
}
