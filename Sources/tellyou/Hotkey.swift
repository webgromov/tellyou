import AppKit
import CoreGraphics

/// Push-to-talk on ctrl+option, held. Listen-only event tap, so the keys still reach other apps.
final class Hotkey {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Control tapped twice on its own: the user wants to type.
    var onDoubleControl: () -> Void = {}

    private var controlDownAt: Date?
    private var lastControlTap = Date.distantPast

    private var tap: CFMachPort?
    private var isPressed = false

    /// Returns false until the app has Accessibility permission.
    func start() -> Bool {
        guard tap == nil else { return true }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            let hotkey = Unmanaged<Hotkey>.fromOpaque(userInfo!).takeUnretainedValue()
            hotkey.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << CGEventType.flagsChanged.rawValue | CGEventMask(1) << CGEventType.keyDown.rawValue,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }

        // What the companion presses itself is not the user's.
        guard event.getIntegerValueField(.eventSourceUserData) != Synthetic.tag else { return }
        if type == .keyDown {
            // Control with a letter is a shortcut, not a tap.
            controlDownAt = nil
            lastControlTap = .distantPast
            return
        }

        let flags = event.flags
        let held = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        if held == .maskControl {
            controlDownAt = Date()
        } else if held.isEmpty, let down = controlDownAt {
            controlDownAt = nil
            if Date().timeIntervalSince(down) < 0.3 {
                if Date().timeIntervalSince(lastControlTap) < 0.45 {
                    lastControlTap = .distantPast
                    onDoubleControl()
                } else {
                    lastControlTap = Date()
                }
            }
        } else {
            controlDownAt = nil
            lastControlTap = .distantPast
        }
        let isHeld = flags.contains(.maskControl) && flags.contains(.maskAlternate)
            && !flags.contains(.maskCommand) && !flags.contains(.maskShift)

        if isHeld && !isPressed {
            isPressed = true
            onPress()
        } else if !isHeld && isPressed {
            isPressed = false
            onRelease()
        }
    }
}
