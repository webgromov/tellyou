import Carbon
import CoreGraphics
import Foundation

/// Marks the events the companion posts itself, so they are not taken for the user's.
enum Synthetic {
    static let tag: Int64 = 0x7E11
    static var last = Date.distantPast

    /// Modifier keys kept down for the click or drag in hand, as [HOLD:option] asks.
    static var held: CGEventFlags = []

    /// Presses the modifiers down, or with nothing lets them all go.
    static func hold(_ flags: CGEventFlags) {
        held = flags
        let codes: [(CGEventFlags, CGKeyCode)] = [(.maskAlternate, 58), (.maskShift, 56), (.maskCommand, 55), (.maskControl, 59)]
        let event = CGEvent(keyboardEventSource: nil, virtualKey: codes.first { flags.contains($0.0) }?.1 ?? 58, keyDown: !flags.isEmpty)
        event?.type = .flagsChanged
        post(event)
        usleep(80_000)
    }

    static func post(_ event: CGEvent?) {
        // A mouse event made here would inherit the modifiers of the last combination pressed:
        // a click after shift+z arrives as a shift-click, a drag as a shift-drag. It carries
        // only the ones held on purpose.
        if let event, event.type != .keyDown, event.type != .keyUp { event.flags = held }
        event?.setIntegerValueField(.eventSourceUserData, value: tag)
        event?.post(tap: .cghidEventTap)
        last = Date()
    }
}

/// Synthetic typing for the mode where the companion does the steps itself.
enum Keyboard {
    static func type(_ text: String) {
        for character in text {
            let units = Array(String(character).utf16)
            for isDown in [true, false] {
                // The real key where there is one: a timeline or a timecode field reads the key,
                // not the text, and would take key 0 for the letter A. Numbers go in as the
                // numeric keypad's: that is the only way DaVinci Resolve takes a timecode, and
                // text fields take them just the same.
                let pad = keypad[character]
                let event = CGEvent(keyboardEventSource: nil, virtualKey: pad ?? codes[character.lowercased()] ?? 0, keyDown: isDown)
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.flags = pad == nil ? [] : .maskNumericPad
                Synthetic.post(event)
            }
            usleep(12_000)
        }
    }

    private static let keypad: [Character: CGKeyCode] = [
        "0": 82, "1": 83, "2": 84, "3": 85, "4": 86, "5": 87, "6": 88, "7": 89, "8": 91, "9": 92,
        ".": 65, "+": 69, "-": 78,
    ]

    private static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
        "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36, "return": 36, "l": 37, "j": 38, "k": 40,
        ";": 41, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "delete": 51,
        "backspace": 51, "escape": 53, "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "forwarddelete": 117,
    ]

    /// Presses a combination written like "cmd+b", "shift+z" or "enter".
    static func press(_ combo: String) {
        let (key, flags) = parse(combo)
        guard let key else { return }
        // The event takes its character from the current layout, so under a Russian one
        // cmd+z would arrive as cmd+я. A letter or digit key carries its Latin character.
        let name = combo.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }).last.map(String.init) ?? ""
        let latin = name.count == 1 && name.first!.isASCII ? Array(name.utf16) : nil
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: isDown)
            event?.flags = flags
            if let latin { event?.keyboardSetUnicodeString(stringLength: latin.count, unicodeString: latin) }
            Synthetic.post(event)
            usleep(30_000)
        }
        // Lets the modifiers go, or the system keeps them "held" for whatever comes next.
        let release = CGEvent(source: nil)
        release?.type = .flagsChanged
        Synthetic.post(release)
    }

    /// Apps like Resolve match shortcuts against the current layout, so under a Russian one a
    /// synthetic cmd+z is not Undo. Switches to the Latin layout and returns how to switch back.
    static func useLatinLayout() -> () -> Void {
        let current = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
        let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard !CFEqual(current, latin) else { return {} }
        TISSelectInputSource(latin)
        usleep(250_000)
        return { TISSelectInputSource(current) }
    }

    /// "cmd+z" -> the key code of Z and the command flag.
    static func parse(_ combo: String) -> (key: CGKeyCode?, flags: CGEventFlags) {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        for part in combo.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "option", "opt", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            default: key = codes[String(part)]
            }
        }
        return (key, flags)
    }
}
