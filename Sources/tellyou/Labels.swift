import AppKit
import ApplicationServices

/// The names the app in front gives its own controls, read through the accessibility API,
/// so the companion says what a button is called instead of guessing from its icon.
enum ScreenLabels {
    private static let roles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider",
        "AXTextField", "AXComboBox", "AXDisclosureTriangle", "AXTab",
    ]

    /// One line per named control: `name @ x1,y1,x2,y2 (on)`, in the screenshot's pixels,
    /// nearest to the pointer first.
    static func collect(pid: pid_t, screenshot: Screenshot, limit: Int = 400) -> String? {
        let started = Date()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var window: CFTypeRef?
        AXUIElementCopyAttributeValue(app, "AXFocusedWindow" as CFString, &window)
        if window == nil { AXUIElementCopyAttributeValue(app, "AXMainWindow" as CFString, &window) }
        guard let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }

        let frame = screenshot.screen.frame
        let top = NSScreen.screens[0].frame.height - frame.maxY
        let scale = CGFloat(screenshot.width) / frame.width
        let mouse = NSEvent.mouseLocation
        let pointer = CGPoint(x: (mouse.x - frame.minX) * scale, y: (frame.maxY - mouse.y) * scale)
        let names = ["AXRole", "AXTitle", "AXDescription", "AXValue", "AXPosition", "AXSize", "AXChildren"] as CFArray

        var found: [(distance: CGFloat, line: String)] = []
        var queue = [window as! AXUIElement]
        var visited = 0
        while !queue.isEmpty, visited < 4000, Date().timeIntervalSince(started) < 0.9 {
            let element = queue.removeFirst()
            visited += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, names, [], &raw) == .success,
                  let values = raw as? [Any], values.count == 7 else { continue }
            if let children = values[6] as? [AXUIElement] { queue += children }
            guard let role = values[0] as? String, roles.contains(role) else { continue }
            // A button the app gives no name is still listed, so it can be hovered for its tooltip.
            let isButton = role == "AXButton" || role == "AXCheckBox"
            let name = [values[2] as? String, values[1] as? String].compactMap { $0 }.first { !$0.isEmpty }
                ?? (isButton ? "(unnamed button)" : nil)
            guard let name, CFGetTypeID(values[4] as CFTypeRef) == AXValueGetTypeID(),
                  CFGetTypeID(values[5] as CFTypeRef) == AXValueGetTypeID() else { continue }
            var origin = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(values[4] as! AXValue, .cgPoint, &origin)
            AXValueGetValue(values[5] as! AXValue, .cgSize, &size)
            let rect = CGRect(
                x: (origin.x - frame.minX) * scale, y: (origin.y - top) * scale,
                width: size.width * scale, height: size.height * scale
            )
            guard rect.width > 2, rect.height > 2, rect.minX >= 0, rect.minY >= 0,
                  rect.maxX <= CGFloat(screenshot.width), rect.maxY <= CGFloat(screenshot.height) else { continue }
            var line = "\(name.prefix(40)) @ \(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.maxX)),\(Int(rect.maxY))"
            if role == "AXCheckBox" || role == "AXRadioButton", let state = values[3] as? NSNumber {
                line += state.intValue == 0 ? " (off)" : " (on)"
            }
            found.append((hypot(rect.midX - pointer.x, rect.midY - pointer.y), line))
        }
        log(String(format: "labels: %d named controls of %d elements in %.2f s", found.count, visited, Date().timeIntervalSince(started)))
        guard !found.isEmpty else { return nil }
        return found.sorted { $0.distance < $1.distance }.prefix(limit).map(\.line).joined(separator: "\n")
    }
}
