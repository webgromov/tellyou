// Draws the installer window's background: swift tools/dmg-background.swift assets/dmg
// The window is 660x400 points; the app icon sits at 180,190 and Applications at 480,190.
import AppKit

let folder = CommandLine.arguments[1]
for scale in [1, 2] {
    let (width, height) = (660, 400)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    let space = CGColorSpaceCreateDeviceRGB()
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

    // A mid violet: Finder writes the icon names in black or in white depending on the
    // system's appearance, and both have to read on it.
    let fill = CGGradient(colorsSpace: space, colors: [color(0.47, 0.34, 0.86), color(0.36, 0.27, 0.74)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(fill, start: CGPoint(x: 0, y: 400), end: CGPoint(x: 660, y: 0), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [color(0.72, 0.56, 1, 0.55), color(0.72, 0.56, 1, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 215), startRadius: 0, endCenter: CGPoint(x: 330, y: 215), endRadius: 330, options: [])

    // The mark's waves, large and faint, in the corner.
    context.setLineCap(.round)
    for (radius, alpha) in [(90.0, 0.13), (150.0, 0.09), (210.0, 0.06)] {
        context.setStrokeColor(color(1, 1, 1, alpha))
        context.setLineWidth(14)
        context.addArc(center: CGPoint(x: 690, y: 430), radius: radius, startAngle: .pi * 1.03, endAngle: .pi * 1.47, clockwise: false)
        context.strokePath()
    }

    // The arrow from the app to the folder.
    context.setStrokeColor(color(1, 1, 1, 0.92))
    context.setLineWidth(7)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 282, y: 212)); context.addLine(to: CGPoint(x: 376, y: 212))
    context.move(to: CGPoint(x: 356, y: 232)); context.addLine(to: CGPoint(x: 378, y: 212)); context.addLine(to: CGPoint(x: 356, y: 192))
    context.strokePath()

    let words = NSAttributedString(string: "Drag tellyou to Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.92),
    ])
    words.draw(at: NSPoint(x: (660 - words.size().width) / 2, y: 52))

    NSGraphicsContext.current = nil
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
}
