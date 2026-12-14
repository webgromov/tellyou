// Draws the installer window's background: swift tools/dmg-background.swift assets/dmg
// The window is 660x400 points; the app icon sits at 180,165 and Applications at 480,165.
// Everything stays in the top 320 points: a Finder with its path bar on shows no more.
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

    // Near black, with a breath of the brand's violet in the middle.
    context.setFillColor(color(0.047, 0.047, 0.058))
    context.fill(CGRect(x: 0, y: 0, width: 660, height: 400))
    let glow = CGGradient(colorsSpace: space, colors: [color(0.64, 0.44, 1, 0.16), color(0.64, 0.44, 1, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 330, y: 235), startRadius: 0, endCenter: CGPoint(x: 330, y: 235), endRadius: 300, options: [])

    // Finder writes the icon names in black: each gets a light plate to stand on.
    context.setFillColor(color(1, 1, 1, 0.9))
    for x in [180.0, 480.0] {
        context.addPath(CGPath(roundedRect: CGRect(x: x - 62, y: 400 - 249 - 12, width: 124, height: 24), cornerWidth: 12, cornerHeight: 12, transform: nil))
    }
    context.fillPath()

    // The arrow from the app to the folder.
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color(1, 1, 1, 0.55))
    context.setLineWidth(3)
    context.move(to: CGPoint(x: 290, y: 237)); context.addLine(to: CGPoint(x: 368, y: 237))
    context.move(to: CGPoint(x: 356, y: 249)); context.addLine(to: CGPoint(x: 369, y: 237)); context.addLine(to: CGPoint(x: 356, y: 225))
    context.strokePath()

    let words = NSAttributedString(string: "Drag tellyou to Applications", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor(white: 1, alpha: 0.55),
    ])
    words.draw(at: NSPoint(x: (660 - words.size().width) / 2, y: 356))

    // Who made it and where it lives.
    let credits = NSAttributedString(string: "Alex Gromov  ·  gromov.live  ·  github.com/webgromov/tellyou", attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor(white: 1, alpha: 0.38),
    ])
    credits.draw(at: NSPoint(x: (660 - credits.size().width) / 2, y: 88))

    NSGraphicsContext.current = nil
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
}
