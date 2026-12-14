import AppKit
import ApplicationServices
import SwiftUI

// The always-on companion that follows the mouse cursor and flies to what Claude points at.
// Behaviour and flight animation adapted from farzaa/clicky (MIT), see THIRD_PARTY.md.

enum Phase {
    case idle, listening, thinking, speaking
}

/// Something the companion shows on screen. Coordinates are points on one screen, origin top left.
enum MarkShape: Equatable {
    case point(CGPoint)
    case box(CGRect)
    case highlight(CGRect)
    case arrow(from: CGPoint, to: CGPoint)
    case circle(CGRect)
    case line(from: CGPoint, to: CGPoint)
    case card(CGPoint)
}

struct Mark: Equatable, Identifiable {
    let id = UUID()
    let shape: MarkShape
    let label: String?
    /// Step number shown next to the comment; nil when the answer has a single mark.
    var step: Int?
    /// Index into the palette, so each mark of an answer has its own colour.
    var color = 0

    /// Where the companion flies to show this mark.
    var anchor: CGPoint {
        switch shape {
        case .point(let point): return point
        case .box(let rect), .highlight(let rect), .circle(let rect): return CGPoint(x: rect.maxX, y: rect.maxY)
        case .arrow(_, let to), .line(_, let to): return to
        case .card(let point): return point
        }
    }

    /// Where a click counts as "the user did this". A card is only read, never clicked.
    var hitArea: CGRect? {
        switch shape {
        case .point(let point): return CGRect(x: point.x - 26, y: point.y - 26, width: 52, height: 52)
        case .box(let rect), .highlight(let rect), .circle(let rect): return rect.insetBy(dx: -6, dy: -6)
        case .arrow(_, let to): return CGRect(x: to.x - 30, y: to.y - 30, width: 60, height: 60)
        case .line(let from, let to):
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
                .insetBy(dx: -14, dy: -14)
        case .card: return nil
        }
    }
}

final class OverlayModel: ObservableObject {
    @Published var phase: Phase = .idle { didSet { onPhase?(phase) } }
    var onPhase: ((Phase) -> Void)?
    /// Called with the comment of the next mark waiting for a click, or nil.
    var onPending: ((String?) -> Void)?
    @Published var audioLevel: CGFloat = 0
    /// Marks waiting for the companion to fly to them and draw them.
    @Published var queue: [Mark] = []
    /// Bumped whenever everything is wiped, so flights in progress know to stop.
    @Published var resetToken = 0
    /// Marks already drawn. They stay on screen until cleared.
    @Published var shapes: [Mark] = [] {
        didSet { onPending?(shapes.last { $0.hitArea != nil }.map { $0.label ?? "" }) }
    }
    @Published var shapesScreenFrame: CGRect = .zero
    @Published var message: String?
    /// What the companion is thinking or looking up right now, shown while it thinks.
    @Published var thought: String?
    /// What it is doing on the web right now: searching for something, reading a page.
    @Published var action: BuddyAction?
    /// The companion hides after 15 seconds without activity.
    @Published var isAwake = true
    /// How far the page under the marks has been scrolled since they were drawn.
    @Published var scroll: CGSize = .zero
    /// The sentence being spoken, shown at the bottom of the screen.
    @Published var caption: String?
    /// Bumped when the companion has something to say: it gives a little hop.
    @Published var hop = 0
    /// Where the pointer went while the user was asking, in screen coordinates: they trace
    /// or circle what the question is about.
    @Published var trail: [CGPoint] = []
    /// When each point of the trail was drawn, for the tail to fade behind the pointer.
    var trailTimes: [Date] = []
    /// The companion is clicking and typing by itself: the screen gets a glowing edge.
    @Published var isDriving = false
    /// Its hand is on the mouse and keys right now, not just thinking or talking about it.
    var isActing = false
    @Published var isNoteHovered = false
    /// The mark under the pointer: its comment is shown even where comments are crowded out.
    @Published var hoveredMark: UUID?
    /// Lines of the note ("title|text"). It outlives the marks: only a click on it or esc removes it.
    @Published var notes: [String] = []
    /// Top left corner of the note, picked from the screenshot; nil puts it in a free corner.
    @Published var noteOrigin: CGPoint?
    /// When the note was shown or last had the mouse over it; it goes away a minute later.
    var noteTouched = Date()
    /// A note the user pointed at is one they are using: it stays for twenty minutes.
    var noteKept = false
    /// Where the note is drawn, in the overlay's own coordinates.
    var noteFrame = CGRect.zero
    /// Where the note's two buttons are, and which one the pointer is over: the overlay lets
    /// the mouse through, so they are hovered and pressed by hand.
    var noteCopyFrame = CGRect.zero
    var noteCloseFrame = CGRect.zero
    @Published var noteButton = ""
    @Published var noteCopied = false
    /// The corner where the note covers the least of what is marked on screen.
    func noteCorner(in size: CGSize) -> Alignment {
        let noteSize = CGSize(width: 292, height: 40 + 38 * CGFloat(notes.count))
        let marked = (shapes + queue).compactMap(\.hitArea)
        let corners: [(Alignment, CGPoint)] = [
            (.topTrailing, CGPoint(x: size.width - noteSize.width - 12, y: 44)),
            (.bottomTrailing, CGPoint(x: size.width - noteSize.width - 12, y: size.height - noteSize.height - 96)),
            (.bottomLeading, CGPoint(x: 12, y: size.height - noteSize.height - 96)),
            (.topLeading, CGPoint(x: 12, y: 44)),
            (.trailing, CGPoint(x: size.width - noteSize.width - 12, y: (size.height - noteSize.height) / 2 - 26)),
            (.leading, CGPoint(x: 12, y: (size.height - noteSize.height) / 2 - 26)),
        ]
        func covered(_ origin: CGPoint) -> CGFloat {
            let rect = CGRect(origin: origin, size: noteSize).insetBy(dx: -16, dy: -16)
            return marked.reduce(0) { sum, area in
                let overlap = rect.intersection(area)
                return sum + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
        }
        return corners.min { covered($0.1) < covered($1.1) }!.0
    }

    /// The answer the current note belongs to.
    var notesToken = -1
}

/// One click-through transparent window per screen, always on top.
final class Overlay {
    let model = OverlayModel()
    private var windows: [NSWindow] = []
    private var lastActivity = Date()
    private var sleepTimer: Timer?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var hoverTimer: Timer?
    var onEscape: (() -> Void)?
    /// The user clicked or pressed a shortcut: "click", or the keys such as "⌘B". Plain typing
    /// is not reported.
    var onUserAction: ((String) -> Void)?
    private var bubbleToken = 0

    /// The companion says a few words in its bubble, without voice.
    func say(_ text: String) {
        bubbleToken += 1
        let token = bubbleToken
        wake()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.message = text }
        model.hop += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + max(4, Double(text.count) * 0.09)) { [weak self] in
            guard let self, self.bubbleToken == token else { return }
            withAnimation(.easeOut(duration: 0.3)) { self.model.message = nil }
        }
    }
    /// The user clicked a marked element; the flag says whether that was the last one.
    var onClicked: ((Mark, Bool) -> Void)?

    init() {
        pressMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            self?.pressedAt = NSEvent.mouseLocation
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            let isDrag = self.pressedAt.map { hypot($0.x - mouse.x, $0.y - mouse.y) > 12 } ?? false
            self.dragStart = isDrag ? self.pressedAt : nil
            self.handleClick()
            self.onUserAction?(isDrag ? "drag" : "click")
        }
        // Drawings stay on what they point at while the page scrolls. A trackpad says exactly how
        // far the content moved; a wheel does not, so the marks step aside instead of lying.
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, !self.model.shapes.isEmpty, self.scrollCarriesMarks() else { return }
            if event.hasPreciseScrollingDeltas, self.paneScrollsExactly {
                self.scrolled(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
            } else {
                // A wheel, or a pane that scrolls its own way (a timeline moves at its own
                // speed, or not at all): how far the content went is unknown, so past a slip
                // of the fingers the marks step aside instead of drifting off what they mark.
                self.unknownScroll += abs(event.scrollingDeltaX) + abs(event.scrollingDeltaY)
                if self.unknownScroll > (event.hasPreciseScrollingDeltas ? 12 : 0) { self.clear() }
            }
        }
        // While the companion drives, the user's own hand on the mouse or keys takes over.
        takeoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .keyDown]) { [weak self] event in
            // Only while it acts: a mouse moved while it thinks or talks takes nothing away.
            guard let self, self.model.isActing else { return }
            let isOurs = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Synthetic.tag
                || Date().timeIntervalSince(Synthetic.last) < 0.3
            guard !isOurs else { return }
            if event.type == .mouseMoved && abs(event.deltaX) + abs(event.deltaY) < 2 { return }
            // A bumped mouse is not a decision: a click, a key, or a second of moving is.
            let now = Date()
            if now.timeIntervalSince(self.strayLast) > 0.5 { self.strayStart = now }
            self.strayLast = now
            guard event.type != .mouseMoved || now.timeIntervalSince(self.strayStart) >= 1 else { return }
            self.strayStart = .distantPast
            self.strayLast = .distantPast
            self.onTakeover?()
        }
        // What is drawn belongs to the app and desktop it was drawn over.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.leaveContext()
        }
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, let target = self.targetApp,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != target else { return }
            // A quick glance at another app is fine; staying there is not.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != target { self.leaveContext() }
            }
        }
        // Esc puts the note away.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Its own Esc, pressed to close a menu, is not the user stopping it.
            let isOurs = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Synthetic.tag
                || Date().timeIntervalSince(Synthetic.last) < 0.3
            if event.keyCode == 53, !isOurs {
                self?.clearNotes()
                self?.onEscape?()
            }
            // Shortcuts and the keys that act on things; what the user types is their business.
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            let acting: [UInt16: String] = [36: "↩", 48: "⇥", 49: "space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑", 53: "esc"]
            if !flags.isEmpty || acting[event.keyCode] != nil {
                var keys = ""
                if flags.contains(.control) { keys += "⌃" }
                if flags.contains(.option) { keys += "⌥" }
                if event.modifierFlags.contains(.shift) { keys += "⇧" }
                if flags.contains(.command) { keys += "⌘" }
                keys += acting[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
                self?.onUserAction?(keys)
            }
        }
        // The overlay lets the mouse through, so the pointer over the note is tracked by hand.
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let frame = self.model.shapesScreenFrame
            let mouse = NSEvent.mouseLocation
            let isOver = !self.model.notes.isEmpty
                && self.model.noteFrame.contains(CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y))
            if isOver != self.model.isNoteHovered { self.model.isNoteHovered = isOver }
            let local = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
            let button = !isOver ? "" : self.model.noteCopyFrame.contains(local) ? "copy"
                : self.model.noteCloseFrame.contains(local) ? "close" : ""
            if button != self.model.noteButton { self.model.noteButton = button }
            let point = CGPoint(x: mouse.x - frame.minX - self.model.scroll.width, y: frame.maxY - mouse.y - self.model.scroll.height)
            let hovered = self.model.shapes
                .filter { $0.hitArea?.contains(point) == true }
                .min { $0.hitArea!.width * $0.hitArea!.height < $1.hitArea!.width * $1.hitArea!.height }?.id
            if hovered != self.model.hoveredMark {
                withAnimation(.easeOut(duration: 0.15)) { self.model.hoveredMark = hovered }
            }
        }
        rebuildWindows()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.rebuildWindows()
        }

        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.model.notes.isEmpty {
                let frame = self.model.shapesScreenFrame
                let mouse = NSEvent.mouseLocation
                if self.model.noteFrame.contains(CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)) {
                    self.model.noteTouched = Date()
                    self.model.noteKept = true
                } else if Date().timeIntervalSince(self.model.noteTouched) > (self.model.noteKept ? 1200 : 60) {
                    self.clearNotes()
                }
            }
            // Awake for as long as something is drawn: the marks wait for the user to act.
            if self.model.phase != .idle || !self.model.queue.isEmpty || self.model.isDriving {
                self.lastActivity = Date()
                return
            }
            let idle = Date().timeIntervalSince(self.lastActivity)
            if self.model.isAwake && idle > 18 {
                withAnimation(.easeOut(duration: 0.6)) { self.model.isAwake = false }
            }
        }
    }

    func wake() {
        lastActivity = Date()
        model.isAwake = true
    }

    /// Queues a mark: the companion flies to it and draws it. A card just appears.
    func add(_ mark: Mark, on screenFrame: CGRect) {
        model.shapesScreenFrame = screenFrame
        if mark.hitArea == nil {
            // The first card of a new answer replaces the old note.
            if model.notesToken != model.resetToken {
                model.notesToken = model.resetToken
                model.notes = []
                model.noteKept = false
            }
            model.noteTouched = Date()
            withAnimation(.easeOut(duration: 0.25)) { model.notes.append(mark.label ?? "") }
        } else {
            // Drawn at once, in step with the voice; the companion flies over to point at it.
            // What was shown before stays as a dim trace behind what is shown now.
            if model.shapes.isEmpty { model.scroll = .zero }
            model.shapes.append(mark)
            model.queue.append(mark)
        }
    }

    private var lastScroll = Date.distantPast
    private var carriesMarks = false
    /// The pane under the pointer is a real scroll area: its content moves as far as the fingers.
    private var paneScrollsExactly = false
    private var unknownScroll: CGFloat = 0

    /// Only what lies in the pane being scrolled moves with it: a scroll over the timeline leaves
    /// the marks on the toolbar above it where they are. Asked once per gesture.
    private func scrollCarriesMarks() -> Bool {
        defer { lastScroll = Date() }
        guard Date().timeIntervalSince(lastScroll) > 0.3 else { return carriesMarks }
        carriesMarks = true
        paneScrollsExactly = false
        unknownScroll = 0
        guard let mouse = CGEvent(source: nil)?.location else { return true }
        // Whatever app is under the pointer: that is the one that scrolls.
        let app = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(app, 0.15)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(mouse.x), Float(mouse.y), &found) == .success else { return true }
        // The pane: the nearest scroll area, or else the smallest thing under the pointer that is
        // big enough to be one.
        var pane: CGRect?
        var current = found
        while let element = current {
            var role: CFTypeRef?, position: CFTypeRef?, size: CFTypeRef?, parent: CFTypeRef?
            AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &role)
            AXUIElementCopyAttributeValue(element, "AXPosition" as CFString, &position)
            AXUIElementCopyAttributeValue(element, "AXSize" as CFString, &size)
            var origin = CGPoint.zero, extent = CGSize.zero
            if let position, let size {
                AXValueGetValue(position as! AXValue, .cgPoint, &origin)
                AXValueGetValue(size as! AXValue, .cgSize, &extent)
            }
            let isScroller = ["AXScrollArea", "AXWebArea"].contains(role as? String ?? "")
            if isScroller || (pane == nil && extent.width >= 200 && extent.height >= 150) {
                pane = CGRect(origin: origin, size: extent)
                if isScroller {
                    paneScrollsExactly = true
                    break
                }
            }
            AXUIElementCopyAttributeValue(element, "AXParent" as CFString, &parent)
            current = parent.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        }
        guard let pane else { return true }
        let frame = model.shapesScreenFrame
        let top = NSScreen.screens[0].frame.height - frame.maxY
        let inside = model.shapes.filter {
            pane.contains(CGPoint(x: frame.minX + $0.anchor.x + model.scroll.width, y: top + $0.anchor.y + model.scroll.height))
        }.count
        carriesMarks = inside * 2 >= model.shapes.count
        return carriesMarks
    }

    /// The page moved under the marks: they move with it, and go once they leave the screen.
    func scrolled(dx: CGFloat, dy: CGFloat) {
        guard !model.shapes.isEmpty else { return }
        model.scroll.width += dx
        model.scroll.height += dy
        let frame = model.shapesScreenFrame
        let visible = model.shapes.contains { mark in
            CGRect(origin: .zero, size: frame.size).insetBy(dx: -40, dy: -40)
                .contains(CGPoint(x: mark.anchor.x + model.scroll.width, y: mark.anchor.y + model.scroll.height))
        }
        if !visible { clear() }
    }

    var onTakeover: (() -> Void)?
    private var takeoverMonitor: Any?
    private var scrollMonitor: Any?
    private var strayStart = Date.distantPast
    private var strayLast = Date.distantPast
    private var pressedAt: CGPoint?
    private var pressMonitor: Any?
    /// Where the press began, when the last mouse action was a drag.
    private(set) var dragStart: CGPoint?

    func clear() {
        model.thought = nil
        model.action = nil
        model.scroll = .zero
        model.queue = []
        model.resetToken += 1
        withAnimation(.easeOut(duration: 0.3)) { model.shapes = [] }
    }

    /// The app the current drawings were made for.
    var targetApp: pid_t?
    var onContextChange: (() -> Void)?

    private func leaveContext() {
        guard !model.isDriving, model.phase == .idle else { return }
        clear()
        clearNotes()
        onContextChange?()
    }

    /// Takes the marks away after a while, unless something newer has replaced them.
    func expireMarks(after seconds: Double) {
        let token = model.resetToken
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, token == self.model.resetToken else { return }
            self.clear()
        }
    }

    func clearNotes() {
        withAnimation(.easeOut(duration: 0.25)) { model.notes = [] }
    }

    /// Nothing is left for the user to click.
    var isAllDone: Bool {
        model.queue.isEmpty && !model.shapes.contains { $0.hitArea != nil }
    }

    /// Does the next marked step for the user: moves the mouse there and clicks.
    /// Clicks the first thing still marked and takes its mark away.
    func clickNext() {
        guard let mark = model.shapes.first(where: { $0.hitArea != nil }) else { return }
        clickPendingTarget()
        withAnimation(.easeOut(duration: 0.3)) { model.shapes.removeAll { $0.id == mark.id } }
    }

    /// Drags along the marked arrow for the user: press at its start, move, let go at its end.
    func dragNext() {
        guard let mark = model.shapes.first(where: { if case .arrow = $0.shape { return true } else { return false } }),
              case .arrow(let from, let to) = mark.shape else { return }
        let frame = model.shapesScreenFrame
        let primaryHeight = NSScreen.screens[0].frame.height
        func screen(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: frame.minX + point.x + model.scroll.width,
                y: primaryHeight - (frame.maxY - point.y - model.scroll.height)
            )
        }
        func post(_ type: CGEventType, _ point: CGPoint) {
            Synthetic.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
        }
        let start = screen(from), end = screen(to)
        post(.mouseMoved, start)
        usleep(200_000)
        post(.leftMouseDown, start)
        usleep(300_000)
        // Apps start a drag only after the pointer has really travelled, and work out where the
        // thing will land while it hovers: a hand's pace, then a short rest over the target.
        for step in 1...40 {
            let t = CGFloat(step) / 40
            post(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            usleep(25_000)
        }
        for _ in 1...4 {
            post(.leftMouseDragged, end)
            usleep(100_000)
        }
        post(.leftMouseUp, end)
        withAnimation(.easeOut(duration: 0.3)) { model.shapes.removeAll { $0.id == mark.id } }
    }

    /// Rests the pointer on a place, so the app shows its tooltip.
    func hover(at local: CGPoint, on frame: CGRect) {
        let primaryHeight = NSScreen.screens[0].frame.height
        let point = CGPoint(x: frame.minX + local.x, y: primaryHeight - (frame.maxY - local.y))
        // A tooltip needs the pointer to arrive and settle, not to appear.
        for nudge in [CGPoint(x: -6, y: 4), CGPoint(x: -2, y: 1), .zero] {
            Synthetic.post(CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: point.x + nudge.x, y: point.y + nudge.y), mouseButton: .left
            ))
            usleep(70_000)
        }
    }

    /// Clicks a place the companion marked, whatever is drawn on screen by now.
    func click(at local: CGPoint, on frame: CGRect) {
        let primaryHeight = NSScreen.screens[0].frame.height
        let point = CGPoint(x: frame.minX + local.x, y: primaryHeight - (frame.maxY - local.y))
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            Synthetic.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
            usleep(60_000)
        }
        withAnimation(.easeOut(duration: 0.3)) {
            model.shapes.removeAll { $0.hitArea?.contains(local) == true }
        }
    }

    func clickPendingTarget() {
        guard let area = model.shapes.last(where: { $0.hitArea != nil })?.hitArea else { return }
        let frame = model.shapesScreenFrame
        // Quartz counts from the top left corner of the primary screen.
        let primaryHeight = NSScreen.screens[0].frame.height
        let point = CGPoint(
            x: frame.minX + area.midX + model.scroll.width,
            y: primaryHeight - (frame.maxY - area.midY - model.scroll.height)
        )

        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            Synthetic.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
            usleep(60_000)
        }
    }

    /// A click on a marked element means the user did that step: its mark goes away.
    private func handleClick() {
        let frame = model.shapesScreenFrame
        let mouse = NSEvent.mouseLocation
        var click = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)

        if !model.notes.isEmpty && model.noteFrame.contains(click) {
            // Only its buttons act: a click on the text goes to the app under the note and
            // does not lose the note.
            if model.noteCopyFrame.insetBy(dx: -4, dy: -4).contains(click) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Note.plainText(of: model.notes), forType: .string)
                model.noteKept = true
                model.noteTouched = Date()
                model.noteCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.model.noteCopied = false }
            } else if model.noteCloseFrame.insetBy(dx: -4, dy: -4).contains(click) {
                clearNotes()
            }
            return
        }
        click.x -= model.scroll.width
        click.y -= model.scroll.height

        // The smallest mark under the click wins, so a button inside an outlined panel counts first.
        let hit = model.shapes
            .filter { $0.hitArea?.contains(click) == true }
            .min { $0.hitArea!.width * $0.hitArea!.height < $1.hitArea!.width * $1.hitArea!.height }
        guard let hit else { return }

        // The newest mark is the step to take; the dim ones before it are only a trace.
        let allDone = model.queue.isEmpty && hit.id == model.shapes.last?.id
        withAnimation(.easeOut(duration: 0.3)) { model.shapes.removeAll { $0.id == hit.id } }
        onClicked?(hit, allDone)
    }

    private func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .screenSaver
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.isReleasedWhenClosed = false
            let hostingView = NSHostingView(rootView: BuddyView(screenFrame: screen.frame, model: model))
            // Without this the notch's safe area shifts everything drawn on a MacBook screen.
            hostingView.safeAreaRegions = []
            // The drawing is the size of the screen; it must not stretch the window back to it.
            hostingView.sizingOptions = []
            window.contentView = hostingView
            // One point narrower than the screen: macOS takes a window that covers the whole screen
            // for a full-screen one and stops drawing the other windows in Mission Control's desktops.
            var frame = screen.frame
            frame.size.width -= 1
            window.setFrame(frame, display: true)
            window.orderFrontRegardless()
            return window
        }
    }
}

private let accent = Color(red: 0.64, green: 0.44, blue: 1.0)
/// Dark edge under every stroke, so drawings read on light and dark apps alike.
private let ink = Color(red: 0.05, green: 0.04, blue: 0.09)
private let restingRotation = -35.0
// Below and to the left of the pointer, out of the way of what the pointer is on.
private let cursorOffset = CGPoint(x: 0, y: 34)

private enum BuddyMode {
    case followingCursor, flying, pointing
}

private struct BuddyView: View {
    let screenFrame: CGRect
    @ObservedObject var model: OverlayModel

    @State private var position: CGPoint = .zero
    @State private var isCursorOnThisScreen = false
    @State private var mode: BuddyMode = .followingCursor
    @State private var isReturningToCursor = false
    @State private var mousePositionWhenReturnStarted: CGPoint = .zero
    @State private var rotation = restingRotation
    @State private var flightScale: CGFloat = 1
    @State private var followTimer: Timer?
    @State private var flightTimer: Timer?
    @State private var isBusy = false
    @State private var bubbleSize = CGSize(width: 120, height: 32)
    /// The mark it sits by, and since when.
    @State private var pointedMark: UUID?
    /// The mark it is on its way to: the bubble already speaks for it during the flight.
    @State private var flightMark: UUID?
    /// The side of the companion the bubble hangs on, for as long as it is out.
    @State private var keptSide: Bool?
    @State private var arrivedAt = Date()
    @State private var landing: CGFloat = 0
    @State private var velocity = CGPoint.zero

    var body: some View {
        ZStack {
            Color.clear

            // The trace of the pointer while the hotkey is held: a short tail that thins out and
            // fades behind the pointer. The whole path still goes to Claude with the question.
            if model.phase == .listening {
                TimelineView(.animation) { timeline in
                    Canvas { context, _ in
                        let life = 0.55
                        let fresh = zip(model.trail, model.trailTimes).compactMap { point, time -> (CGPoint, Double)? in
                            let age = timeline.date.timeIntervalSince(time)
                            guard age < life else { return nil }
                            return (CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y), 1 - age / life)
                        }
                        for (from, to) in zip(fresh, fresh.dropFirst()) {
                            var segment = Path()
                            segment.move(to: from.0)
                            segment.addLine(to: to.0)
                            let strength = to.1 * to.1
                            context.stroke(segment, with: .color(accent.opacity(0.25 * strength)),
                                           style: StrokeStyle(lineWidth: 3 + 7 * strength, lineCap: .round))
                            context.stroke(segment, with: .color(accent.opacity(0.95 * strength)),
                                           style: StrokeStyle(lineWidth: 1 + 2.2 * strength, lineCap: .round))
                        }
                    }
                }
                .allowsHitTesting(false)
            }

            if model.shapesScreenFrame == screenFrame {
                let layout = MarkView.tagLayout(for: model.shapes, hovered: model.hoveredMark, in: screenFrame.size)
                ForEach(model.shapes) { mark in
                    MarkView(
                        mark: mark, screenSize: screenFrame.size,
                        tagNudge: layout.nudges[mark.id] ?? 0, showsLabel: !layout.hidden.contains(mark.id)
                    )
                        // Bright: the newest one and the one under the pointer. The rest are a trace.
                        .opacity(mark.id == model.shapes.last?.id || mark.id == model.hoveredMark ? 1 : 0.38)
                        .animation(.easeOut(duration: 0.3), value: model.shapes.count)
                        .offset(model.scroll)
                        .transition(.opacity)
                }

                // The words being spoken, for when the sound is off or the room is loud.
                if let caption = model.caption {
                    Text(caption)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.96))
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .frame(maxWidth: 640)
                        .fixedSize()
                        .glass(radius: 15)
                        // Down below, unless the companion is busy there: then up top.
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: position.y > screenFrame.height - 190 ? .top : .bottom)
                        .padding(.bottom, 84)
                        .padding(.top, 64)
                        .transition(.opacity)
                        .id(caption)
                }
                // All cards of the answer live in one small note in the corner.
                if !model.notes.isEmpty {
                    let note = Note(lines: model.notes, isHovered: model.isNoteHovered, button: model.noteButton,
                                    isCopied: model.noteCopied, model: model)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.noteFrame = $0 }
                    if let origin = model.noteOrigin {
                        note
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .offset(x: origin.x, y: origin.y)
                            .transition(.opacity)
                    } else {
                        note
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.noteCorner(in: screenFrame.size))
                            .padding(.top, 44)
                            .padding(.bottom, 96)
                            .padding(.horizontal, 12)
                            .transition(.opacity)
                    }
                }
            }

            if model.isDriving {
                Rectangle()
                    .strokeBorder(accent, lineWidth: 5)
                    .blur(radius: 8)
                    .overlay(Rectangle().strokeBorder(accent.opacity(0.85), lineWidth: 1.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }

            // One glass bubble by its side: its thoughts while it thinks, its remark once it has one.
            if let bubble {
                // The bubble is the companion's: level with it, on the side away from the thing
                // it speaks for, and never over that thing.
                let area = spokenMark?.hitArea
                // By the user's pointer it keeps to the left, out of the pointer's way.
                // On the way to a mark its place is worked out for where the companion will
                // stand there, so it takes that place once and does not shift on arrival.
                let towards = mode == .flying && !isReturningToCursor
                let stand = towards ? spokenMark.map { seat(for: $0).point } ?? position : position
                let wantsRight = (mode == .pointing || towards) && (area.map { stand.x >= $0.midX } ?? true)
                // Its side is chosen for the widest bubble there can be, not for the words in it
                // now: a longer or shorter remark then never sends it over to the other side.
                let widest = max(bubbleSize.width, 264)
                let roomRight = stand.x + 18 + widest <= screenFrame.width - 8
                let roomLeft = stand.x - 18 - widest >= 8
                let wanted = wantsRight ? (roomRight || !roomLeft) : !roomLeft
                // While it is out it keeps the side it has: it does not cross over the companion
                // because the next words are a remark and not a name, only when it runs out of room.
                let fitsRight = keptSide == true && roomRight ? true : keptSide == false && roomLeft ? false : wanted
                let beside = CGPoint(
                    x: fitsRight ? position.x + 18 : max(8, position.x - 18 - bubbleSize.width),
                    y: max(8, min(position.y - bubbleSize.height / 2, screenFrame.height - bubbleSize.height - 8))
                )
                // Still on top of the thing (the pointer is inside it): step under it, or over it.
                // A whole panel is not hidden by a small bubble: there it stays by the companion.
                let covers = area.map {
                    $0.width * $0.height <= 30_000 && $0.intersects(CGRect(
                        x: fitsRight ? stand.x + 18 : stand.x - 18 - widest,
                        y: stand.y - bubbleSize.height / 2, width: widest, height: bubbleSize.height
                    ))
                } ?? false
                let under = area ?? .zero
                let origin = covers
                    ? CGPoint(
                        x: max(8, min(under.minX, screenFrame.width - bubbleSize.width - 8)),
                        y: under.maxY + 8 + bubbleSize.height <= screenFrame.height - 8 ? under.maxY + 8 : under.minY - 8 - bubbleSize.height
                    )
                    : beside
                // It grows out of the companion and shrinks back into it: the point is the
                // companion's own place in this screen-sized layer, not the layer's edge.
                let root = UnitPoint(
                    x: (covers ? origin.x : position.x) / max(screenFrame.width, 1),
                    y: (covers ? origin.y : position.y) / max(screenFrame.height, 1)
                )
                BuddyBubble(
                    text: bubble.text, isThought: bubble.isThought, glyph: bubble.glyph, verb: bubble.verb,
                    color: bubble.isLabel ? spokenMark.map { palette[$0.color % palette.count] } ?? accent : accent
                )
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { bubbleSize = $0 }
                    .onChange(of: fitsRight, initial: true) { _, side in keptSide = side }
                    .onDisappear { keptSide = nil }
                    // Beside the companion it hangs by the edge that faces it, so it grows and
                    // shrinks away from the companion and never has to catch up with its own size;
                    // it moves with the companion as one piece, with no spring of its own.
                    .frame(
                        width: covers ? nil : max(0, fitsRight ? screenFrame.width - position.x - 18 : position.x - 18),
                        height: covers ? nil : 0,
                        alignment: covers ? .topLeading : (fitsRight ? .leading : .trailing)
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(
                        x: covers ? origin.x : (fitsRight ? position.x + 18 : 0),
                        y: covers ? origin.y : max(8 + bubbleSize.height / 2, min(position.y, screenFrame.height - 8 - bubbleSize.height / 2))
                    )
                    .offset(mode == .pointing ? model.scroll : .zero)
                    // One bubble all the way: it changes its words and its place as one piece. It
                    // pops out of the companion on a spring, and when it goes it swells a touch and
                    // snaps back into it.
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.4, anchor: root).combined(with: .opacity)
                            .animation(.spring(response: 0.34, dampingFraction: 0.58)),
                        removal: .scale(scale: 0.05, anchor: root).combined(with: .opacity)
                            .animation(.timingCurve(0.5, -0.5, 0.74, 0.35, duration: 0.28))
                    ))
            }

            // A ring where it lands, in the colour of what it has come to show.
            Circle()
                .stroke(spokenMark.map { palette[$0.color % palette.count] } ?? accent, lineWidth: 2)
                .frame(width: 18, height: 18)
                .scaleEffect(0.4 + landing * 2.4)
                .opacity(landing > 0 ? Double(1 - landing) : 0)
                .position(position)
                .offset(model.scroll)

            // Showing something, it is the arrow: it flies nose first, wags and pecks at the thing.
            TimelineView(.animation) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                let isPointing = mode == .pointing
                let wag = isPointing ? sin(time * 6) * 5 : model.phase == .speaking ? sin(time * 3.2) * 4 : sin(time * 1.3) * 1.5
                let peck = isPointing ? CGFloat(sin(time * 5) + 1) * 1.6 : 0
                Triangle()
                    .fill(accent)
                    .frame(width: 16, height: 16)
                    .rotationEffect(.degrees(rotation + wag))
                    .shadow(color: accent.opacity(isPointing ? 0.7 : 0), radius: 6)
                    .shadow(color: ink.opacity(0.45), radius: 3, y: 2)
                    .scaleEffect(flightScale * (1 + CGFloat(sin(time * 2.2)) * 0.05))
                    .offset(
                        x: sin(rotation * .pi / 180) * peck * 1.4,
                        y: -cos(rotation * .pi / 180) * peck * 1.4
                    )
            }
            .frame(width: 40, height: 40)
            .scaleEffect(model.isAwake ? (isArrow ? 1 : 0.3) : 0.2)
            .animation(.spring(response: 0.3, dampingFraction: 0.55), value: isArrow)
            .animation(.spring(response: 0.35, dampingFraction: 0.5), value: model.isAwake)
            .opacity(isVisible && isArrow ? 1 : 0)
            .position(position)
            .offset(mode == .pointing ? model.scroll : .zero)
                        .animation(mode == .flying ? nil : .easeInOut(duration: 0.3), value: rotation)

            // Otherwise a small reticle that changes shape with what it is doing.
            Reticle(form: form, level: model.audioLevel)
                .frame(width: 44, height: 44)
                .scaleEffect(isArrow ? 0.3 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.55), value: isArrow)
                .opacity(isArrow ? 0 : 1)
                // Pops out when called, shrinks away when it goes to sleep.
                .scaleEffect(model.isAwake ? 1 : 0.2)
                .animation(.spring(response: 0.35, dampingFraction: 0.5), value: model.isAwake)
                .opacity(isVisible ? 1 : 0)
                .position(position)
                .offset(mode == .pointing ? model.scroll : .zero)
                                .animation(.easeIn(duration: 0.2), value: isVisible)
        }
        .frame(width: screenFrame.width, height: screenFrame.height)
        .ignoresSafeArea()
        // The bubble pops out of the companion and folds back into it.
        .animation(.smooth(duration: 0.22), value: bubble?.text)
        .onAppear(perform: startFollowingCursor)
        .onDisappear {
            followTimer?.invalidate()
            flightTimer?.invalidate()
        }
        .onChange(of: model.queue.count) { _, _ in
            if !isBusy && !model.queue.isEmpty && model.shapesScreenFrame == screenFrame { visitNext() }
        }
        .onChange(of: model.hop) { _, _ in
            guard mode != .flying else { return }
            withAnimation(.spring(response: 0.18, dampingFraction: 0.45)) { flightScale = 1.5 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { flightScale = 1 }
            }
        }
        .onChange(of: model.resetToken) { _, _ in
            isBusy = false
            if mode != .followingCursor { resumeFollowing() }
        }
    }

    private var form: Reticle.Form {
        switch model.phase {
        case .listening: return .listening
        case .thinking: return .thinking
        default: break
        }
        // Whenever it points at something, also while it drives, it is the arrow.
        if mode == .flying { return .flying }
        if mode == .pointing { return .locked }
        if model.isDriving { return .driving }
        return model.phase == .speaking ? .speaking : .idle
    }

    private var isArrow: Bool { form == .flying || form == .locked }

    /// Only one screen shows the buddy at a time, and only while it is awake.
    private var isVisible: Bool {
        guard model.isAwake else { return false }
        return mode == .followingCursor ? isCursorOnThisScreen : true
    }

    /// The mark the bubble speaks for: the one the companion sits by, or, back at the pointer,
    /// the one the pointer is over.
    private var spokenMark: Mark? {
        guard model.shapesScreenFrame == screenFrame else { return nil }
        let id = mode == .pointing ? pointedMark : mode == .followingCursor ? model.hoveredMark
            : isReturningToCursor ? nil : flightMark
        return model.shapes.first { $0.id == id }
    }

    private var bubble: (text: String, isThought: Bool, isLabel: Bool, glyph: String?, verb: String?)? {
        guard isVisible else { return nil }
        // What it is doing comes first: a lookup, then a thought, whatever the voice is at.
        if let action = model.action {
            switch (action.kind, action.subject) {
            case (.search, let query?): return (query, true, false, "magnifyingglass", t("Searching"))
            case (.read, let site?): return (site, true, false, "globe", t("Reading"))
            case (.service, let name?): return (name, true, false, "puzzlepiece.extension", t("Looking in"))
            default: return (t("Searching the web…"), true, false, "magnifyingglass", nil)
            }
        }
        if let thought = model.thought { return (thought, true, false, nil, nil) }
        if let message = model.message { return (message, false, false, nil, nil) }
        guard let label = spokenMark?.label, !label.isEmpty else { return nil }
        return (label, false, true, nil, nil)
    }

    /// Where it stands to show a mark and which way its nose looks: outside the thing, at the
    /// first corner that is on screen and not on another mark.
    private func seat(for mark: Mark) -> (point: CGPoint, rotation: Double) {
        let body: CGRect
        switch mark.shape {
        case .box(let rect), .highlight(let rect), .circle(let rect): body = rect
        default: body = CGRect(origin: mark.anchor, size: .zero)
        }
        let corners = [
            (CGPoint(x: body.maxX, y: body.maxY), CGPoint(x: 8, y: 12)),
            (CGPoint(x: body.minX, y: body.maxY), CGPoint(x: -8, y: 12)),
            (CGPoint(x: body.maxX, y: body.minY), CGPoint(x: 8, y: -12)),
            (CGPoint(x: body.minX, y: body.minY), CGPoint(x: -8, y: -12)),
        ]
        let screen = CGRect(origin: .zero, size: screenFrame.size).insetBy(dx: 20, dy: 20)
        // A zone outline is no obstacle: the things inside it are pointed at from inside it.
        let others = model.shapes.filter { $0.id != mark.id }.compactMap(\.hitArea)
            .filter { $0.width * $0.height <= 30_000 }
        let (corner, step) = corners.first { corner, step in
            let point = CGPoint(x: corner.x + step.x, y: corner.y + step.y)
            return screen.contains(point) && !others.contains { $0.contains(point) }
        } ?? corners[0]
        return (
            CGPoint(x: corner.x + step.x, y: corner.y + step.y),
            atan2(-step.y, -step.x) * 180 / .pi + 90
        )
    }

    private func localPoint(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - screenFrame.minX, y: screenFrame.maxY - screenPoint.y)
    }

    private var positionByCursor: CGPoint {
        let mouse = localPoint(NSEvent.mouseLocation)
        return CGPoint(x: max(mouse.x + cursorOffset.x, 16), y: min(mouse.y + cursorOffset.y, screenFrame.height - 16))
    }

    // MARK: - Following the cursor

    private func startFollowingCursor() {
        isCursorOnThisScreen = screenFrame.contains(NSEvent.mouseLocation)
        position = positionByCursor

        followTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            let mouseLocation = NSEvent.mouseLocation
            isCursorOnThisScreen = screenFrame.contains(mouseLocation)

            switch mode {
            case .followingCursor:
                // It is not glued to the pointer: it is pulled after it on a soft spring, so it
                // lags a little on a fast move and settles without a wobble. At rest it is still.
                let home = positionByCursor
                let target = home
                let offset = CGPoint(x: target.x - position.x, y: target.y - position.y)
                if hypot(offset.x, offset.y) > 900 {
                    position = home
                    velocity = .zero
                } else {
                    let dt = 1.0 / 60
                    velocity.x += (140 * offset.x - 24 * velocity.x) * dt
                    velocity.y += (140 * offset.y - 24 * velocity.y) * dt
                    position = CGPoint(x: position.x + velocity.x * dt, y: position.y + velocity.y * dt)
                }
            case .flying where isReturningToCursor:
                // Moving the mouse during the return flight snaps the buddy back to it.
                let mouse = localPoint(mouseLocation)
                let moved = hypot(mouse.x - mousePositionWhenReturnStarted.x, mouse.y - mousePositionWhenReturnStarted.y)
                if moved > 100 { resumeFollowing() }
            case .pointing:
                // Shown and said: it goes back to the pointer. The mark stays.
                if model.phase != .speaking, model.queue.isEmpty, !isBusy, Date().timeIntervalSince(arrivedAt) > 2.5 {
                    flyBackToCursor()
                }
            default:
                break
            }
        }
    }

    // MARK: - Showing marks

    /// Flies to the next queued mark and draws it on arrival, until the queue is empty.
    private func visitNext() {
        guard !model.queue.isEmpty else {
            isBusy = false
            flyBackToCursor()
            return
        }
        isBusy = true
        // Running behind the voice: go straight to the newest mark.
        let mark = model.queue.removeLast()
        model.queue = []
        let token = model.resetToken

        let seat = seat(for: mark)
        // The bubble takes the next name at once and rides along: it changes its words where
        // it hangs instead of closing here and opening again over there.
        withAnimation(.smooth(duration: 0.22)) { flightMark = mark.id }
        mode = .flying
        isReturningToCursor = false

        animateFlight(to: seat.point) {
            guard token == model.resetToken else { return }
            mode = .pointing
            rotation = seat.rotation
            pointedMark = mark.id
            arrivedAt = Date()
            // Lands with a bounce and a ring.
            flightScale = 1.45
            withAnimation(.spring(response: 0.35, dampingFraction: 0.45)) { flightScale = 1 }
            landing = 0.001
            withAnimation(.easeOut(duration: 0.55)) { landing = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { landing = 0 }
            isBusy = false
            if !model.queue.isEmpty { visitNext() }
        }
    }

    private func flyBackToCursor() {
        mousePositionWhenReturnStarted = localPoint(NSEvent.mouseLocation)
        mode = .flying
        isReturningToCursor = true
        animateFlight(to: positionByCursor) {
            resumeFollowing()
        }
    }

    private func resumeFollowing() {
        flightTimer?.invalidate()
        flightTimer = nil
        mode = .followingCursor
        velocity = .zero
        isReturningToCursor = false
        rotation = restingRotation
        flightScale = 1
    }

    /// Flies along a quadratic bezier arc, facing the direction of travel
    /// and swelling at the midpoint.
    private func animateFlight(to end: CGPoint, onComplete: @escaping () -> Void) {
        flightTimer?.invalidate()

        let start = position
        let distance = hypot(end.x - start.x, end.y - start.y)
        let duration = min(max(distance / 1500, 0.35), 0.8)
        let totalFrames = Int(duration * 60)
        var frame = 0

        let control = CGPoint(
            x: (start.x + end.x) / 2,
            y: (start.y + end.y) / 2 - min(distance * 0.2, 80)
        )

        flightTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            frame += 1
            if frame > totalFrames {
                flightTimer?.invalidate()
                flightTimer = nil
                position = end
                flightScale = 1
                onComplete()
                return
            }

            let linear = Double(frame) / Double(totalFrames)
            let t = linear * linear * (3 - 2 * linear)      // smoothstep
            let u = 1 - t

            position = CGPoint(
                x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
            )

            let tangentX = 2 * u * (control.x - start.x) + 2 * t * (end.x - control.x)
            let tangentY = 2 * u * (control.y - start.y) + 2 * t * (end.y - control.y)
            rotation = atan2(tangentY, tangentX) * 180 / .pi + 90
            flightScale = 1 + sin(linear * .pi) * 0.3
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        let size = min(rect.width, rect.height)
        let height = size * sqrt(3) / 2
        var path = Path()
        // Longer than wide, with a notch at the back, so the nose is the only sharp end.
        path.move(to: CGPoint(x: rect.midX, y: rect.midY - height / 1.3))
        path.addLine(to: CGPoint(x: rect.midX - size * 0.42, y: rect.midY + height / 2.2))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.midY + height / 5))
        path.addLine(to: CGPoint(x: rect.midX + size * 0.42, y: rect.midY + height / 2.2))
        path.closeSubpath()
        return path
    }
}

/// What the companion has to say, in one piece of glass: a quiet running thought while it
/// works something out, then its remark in full voice.
private struct BuddyBubble: View {
    let text: String
    let isThought: Bool
    /// A lookup in progress: its sign, and the quiet word before what is looked up.
    var glyph: String?
    var verb: String?
    /// The colour of the mark it speaks for, so the words and the outline read as one.
    var color = accent

    private var words: some View {
        (Text(verb.map { $0 + "  " } ?? "").foregroundStyle(.white.opacity(0.5))
            + Text(text).fontWeight(verb == nil ? nil : .medium).foregroundStyle(.white.opacity(verb == nil ? (isThought ? 0.74 : 0.96) : 0.94)))
            .font(.system(size: isThought ? 11.5 : 12.5, weight: isThought ? .regular : .medium))
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .contentTransition(.opacity)
    }

    var body: some View {
        HStack(alignment: .top, spacing: glyph != nil || isThought ? 8 : 0) {
            Group {
                if let glyph {
                    // The lens goes round in a small circle while it looks; a page just breathes.
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate
                        let looks = glyph == "magnifyingglass"
                        Image(systemName: glyph)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(color)
                            .offset(x: looks ? cos(time * 3.2) * 1.5 : 0, y: looks ? sin(time * 3.2) * 1.5 : 0)
                            .opacity(looks ? 1 : 0.6 + 0.4 * (0.5 + 0.5 * sin(time * 2.6)))
                    }
                } else if isThought {
                    // Three beads that take turns lighting up: still thinking.
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate
                        HStack(spacing: 2.5) {
                            ForEach(0..<3, id: \.self) { index in
                                Circle()
                                    .fill(color)
                                    .frame(width: 3.5, height: 3.5)
                                    .opacity(0.35 + 0.65 * max(0, sin(time * 4.2 - Double(index) * 0.9)))
                            }
                        }
                    }
                }
            }
            // A remark or a name needs no sign: the words on the tinted glass are enough.
            .frame(width: glyph != nil || isThought ? 16 : 0, height: 16)
            .opacity(glyph != nil || isThought ? 1 : 0)

            // Short words hug the glass; longer ones wrap inside a fixed measure.
            if text.count <= 32 {
                words.lineLimit(1).fixedSize()
            } else {
                words
                    .lineLimit(isThought ? 2 : 4)
                    .frame(width: 236, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, glyph != nil || isThought ? 9 : 13)
        .padding(.trailing, 14)
        .padding(.vertical, 8)
        .glass(radius: 15, tint: color.opacity(isThought ? 0.07 : 0.16), strength: isThought ? 0.6 : 0.78)
        .animation(.smooth(duration: 0.22), value: isThought)
    }
}

/// The companion's body: a reticle with a shape for each thing it can be doing.
private struct Reticle: View {
    enum Form { case idle, listening, thinking, speaking, flying, locked, driving }
    let form: Form
    let level: CGFloat

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let line = StrokeStyle(lineWidth: 1.8, lineCap: .round)
                let breath = CGFloat(sin(time * 2.2))

                func ring(_ radius: CGFloat, from: Double = 0, to: Double = 360, turn: Double = 0, opacity: Double = 1, width: CGFloat = 1.8) {
                    var path = Path()
                    path.addArc(center: center, radius: radius, startAngle: .degrees(from + turn), endAngle: .degrees(to + turn), clockwise: false)
                    context.stroke(path, with: .color(accent.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineCap: .round))
                }
                func ticks(from inner: CGFloat, to outer: CGFloat, turn: Double = 0) {
                    for quarter in 0..<4 {
                        let angle = (Double(quarter) * 90 + turn) * .pi / 180
                        var path = Path()
                        path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                        path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                        context.stroke(path, with: .color(accent), style: line)
                    }
                }
                func dot(_ radius: CGFloat, opacity: Double = 1) {
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(accent.opacity(opacity)))
                }

                switch form {
                case .idle:
                    // At rest: a firefly that stays put and only breathes a little.
                    let glow = (sin(time * 1.2) + 1) / 2
                    let spot = center
                    func disc(_ radius: CGFloat, _ opacity: Double) {
                        let rect = CGRect(x: spot.x - radius, y: spot.y - radius, width: radius * 2, height: radius * 2)
                        context.fill(Path(ellipseIn: rect), with: .color(accent.opacity(opacity)))
                    }
                    disc(8 + CGFloat(glow) * 2, 0.10 + glow * 0.08)
                    disc(5, 0.22 + glow * 0.12)
                    disc(2.8 + CGFloat(glow) * 0.5, 1)
                case .listening:
                    // Hearing: the ring opens with the voice.
                    let loud = pow(min(max(level - 0.008, 0) * 2.85, 1), 0.76)
                    let radius = 6 + loud * 7 + breath * 0.5
                    ring(radius, from: 20, to: 70, turn: time * 60)
                    ring(radius, from: 110, to: 160, turn: time * 60)
                    ring(radius, from: 200, to: 250, turn: time * 60)
                    ring(radius, from: 290, to: 340, turn: time * 60)
                    dot(2 + loud * 2.5)
                case .thinking:
                    // Searching: two arcs sweep round in opposite directions.
                    ring(8.5, from: 0, to: 110, turn: time * 420)
                    ring(8.5, from: 180, to: 290, turn: time * 420)
                    ring(4.5, from: 0, to: 200, turn: -time * 300, opacity: 0.7, width: 1.5)
                case .speaking:
                    // Talking: the firefly flickers with the words and sends out rings.
                    let wave = CGFloat((time * 1.3).truncatingRemainder(dividingBy: 1))
                    ring(4 + wave * 10, opacity: Double(1 - wave) * 0.7, width: 1.4)
                    dot(6, opacity: 0.25)
                    dot(3 + CGFloat(sin(time * 9)) * 0.7)
                case .flying:
                    // On the way: pulled in tight.
                    ring(5)
                    dot(2.2)
                case .locked:
                    // On target: square brackets that close in on it.
                    let half = 8.5 + CGFloat(sin(time * 5)) * 1.3
                    let arm: CGFloat = 4.5
                    for (dx, dy) in [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)] {
                        let corner = CGPoint(x: center.x + dx * half, y: center.y + dy * half)
                        var path = Path()
                        path.move(to: CGPoint(x: corner.x - dx * arm, y: corner.y))
                        path.addLine(to: corner)
                        path.addLine(to: CGPoint(x: corner.x, y: corner.y - dy * arm))
                        context.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    dot(2.4)
                case .driving:
                    // Hands on the controls: a computer in a dark disc with arcs turning round it.
                    let disc = CGRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)
                    context.fill(Path(ellipseIn: disc), with: .color(ink.opacity(0.9)))
                    ring(14, opacity: 0.28, width: 1.6)
                    ring(14, from: 20, to: 130, turn: time * 150, width: 2.2)
                    ring(14, from: 200, to: 310, turn: time * 150, width: 2.2)
                    let screen = CGRect(x: center.x - 7, y: center.y - 6.5, width: 14, height: 9.5)
                    context.fill(Path(roundedRect: screen, cornerRadius: 2), with: .color(accent))
                    var stand = Path()
                    stand.move(to: CGPoint(x: center.x, y: center.y + 3))
                    stand.addLine(to: CGPoint(x: center.x, y: center.y + 6))
                    stand.move(to: CGPoint(x: center.x - 3.5, y: center.y + 6.5))
                    stand.addLine(to: CGPoint(x: center.x + 3.5, y: center.y + 6.5))
                    context.stroke(stand, with: .color(accent), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                }
            }
            .shadow(color: accent.opacity(form == .idle ? 0.35 : 0.75), radius: 5)
            .shadow(color: ink.opacity(0.5), radius: 2, y: 1)
        }
    }
}

/// A comment: a dark pill that reads over any app, with the step number in the accent colour.
private struct Tag: View {
    let text: String
    let step: Int?
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if step == nil {
                Circle().fill(color).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            }
            if let step {
                Text("\(step)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ink)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(color, in: Circle())
            }
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, step == nil ? 9 : 5)
        .padding(.trailing, 11)
        .padding(.vertical, 5)
        .frame(maxWidth: 300, alignment: .leading)
        .fixedSize()
        .glass(radius: 14)
    }
}

/// One colour per mark of an answer; each stays readable on dark and light interfaces
/// thanks to the dark halo drawn under every stroke.
let palette: [Color] = [
    accent,
    Color(red: 0.24, green: 0.78, blue: 1.0),
    Color(red: 0.56, green: 0.90, blue: 0.30),
    Color(red: 1.0, green: 0.42, blue: 0.72),
    Color(red: 1.0, green: 0.82, blue: 0.22),
    Color(red: 1.0, green: 0.55, blue: 0.2),
]

/// The cards of an answer as one note that stays until it is clicked or esc is pressed.
/// Each line is "title|text"; a title made of keys is drawn as keycaps.
/// Reveals a line of the note letter by letter. Keys and list markers appear at once; only
/// the words are typed.
private struct TypedLine<Content: View>: View {
    let text: String
    @ViewBuilder let content: (String) -> Content
    @State private var shown = 0

    var body: some View {
        content(visible)
            .task {
                let characters = text.count
                var count = fixed
                while count < characters {
                    shown = count
                    try? await Task.sleep(for: .milliseconds(18))
                    count += 1
                }
                shown = characters
            }
    }

    /// What is on the line before the typing starts.
    private var fixed: Int {
        if let bar = text.firstIndex(of: "|") { return text.distance(from: text.startIndex, to: bar) + 1 }
        if let marker = text.firstMatch(of: #/^(#+|\d+[.)]|-|•)\s+/#) { return marker.0.count }
        return 0
    }

    private var visible: String {
        var part = String(text.prefix(max(shown, fixed)))
        // Close what is half typed so the markup never shows.
        if part.components(separatedBy: "**").count % 2 == 0 { part += "**" }
        if part.filter({ $0 == "`" }).count % 2 == 1 { part += "`" }
        return part
    }
}

private struct Note: View {
    let lines: [String]
    let isHovered: Bool
    /// "copy" or "close" while the pointer is over that button.
    let button: String
    let isCopied: Bool
    let model: OverlayModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    // Typed out as it arrives, like a note being written while the buddy talks.
                    TypedLine(text: lines[index].trimmingCharacters(in: .whitespaces)) { row($0) }
                        .id("\(index) \(lines[index])")
                    // Hairlines only between shortcut rows; text reads as one piece.
                    if index < lines.count - 1, lines[index].contains("|"), lines[index + 1].contains("|") {
                        Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // What can be done with the note: take its text, or put it away.
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: isCopied ? "checkmark" : "square.on.square")
                        .font(.system(size: 10, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(isCopied ? t("Copied") : t("Copy"))
                        .font(.system(size: 11, weight: .medium))
                        .contentTransition(.opacity)
                }
                .foregroundStyle(isCopied ? Color(red: 0.45, green: 0.9, blue: 0.6) : .white.opacity(button == "copy" ? 1 : 0.78))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(.white.opacity(button == "copy" ? 0.2 : 0.1), in: Capsule(style: .continuous))
                .scaleEffect(button == "copy" ? 1.03 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.noteCopyFrame = $0 }
                Spacer(minLength: 0)
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(button == "close" ? 1 : 0.7))
                    .frame(width: 24, height: 24)
                    .background(.white.opacity(button == "close" ? 0.2 : 0.1), in: Circle())
                    .scaleEffect(button == "close" ? 1.06 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.noteCloseFrame = $0 }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.black.opacity(0.22))
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.09)).frame(height: 1) }
            // Quiet until the pointer comes to the note.
            .opacity(isHovered || isCopied ? 1 : 0.8)
            .animation(.easeOut(duration: 0.16), value: button)
            .animation(.easeOut(duration: 0.2), value: isHovered)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isCopied)
        }
        .frame(width: 292, alignment: .leading)
        .glass(radius: 18)
    }

    /// The note as plain text for the clipboard: no markup, a shortcut row as "keys - what".
    static func plainText(of lines: [String]) -> String {
        lines.map { line -> String in
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") { text = String(text.drop { $0 == "#" || $0 == " " }) }
            if text.hasPrefix("• ") { text = "- " + text.dropFirst(2) }
            if let bar = text.firstIndex(of: "|") {
                text = text[..<bar].trimmingCharacters(in: .whitespaces) + " - " + text[text.index(after: bar)...].trimmingCharacters(in: .whitespaces)
            }
            return text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        }.joined(separator: "\n")
    }

    /// One line of the note: a heading, a shortcut, a step, a bullet or plain text.
    @ViewBuilder
    private func row(_ line: String) -> some View {
        if line.hasPrefix("#") {
            Text(line.drop { $0 == "#" || $0 == " " })
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.top, 8)
                .padding(.bottom, 4)
        } else if line.contains("|") {
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            HStack(alignment: .center, spacing: 10) {
                title(parts.first ?? "")
                    .frame(minWidth: 62, alignment: .leading)
                if parts.count > 1 { body(parts[1]) }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
        } else if let step = line.firstMatch(of: #/^(\d+)[.)]\s+(.*)$/#) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(step.1)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 17)
                    .background(accent.opacity(0.75), in: Circle())
                body(String(step.2))
            }
            .padding(.vertical, 5)
        } else if line.hasPrefix("- ") || line.hasPrefix("• ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(accent).frame(width: 5, height: 5).offset(y: -2).frame(width: 17)
                body(String(line.dropFirst(2)))
            }
            .padding(.vertical, 4)
        } else {
            body(line).padding(.vertical, 5)
        }
    }

    /// Text with inline **bold** and `code`.
    private func body(_ text: String) -> some View {
        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.88))
            .lineSpacing(1.5)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Keys become keycaps with Mac symbols; anything else stays a plain accent title.
    @ViewBuilder
    private func title(_ text: String) -> some View {
        let tokens = text.replacingOccurrences(of: "+", with: " ").split(separator: " ").map { Self.symbol(String($0)) }
        if tokens.contains(where: Self.isKey) {
            HStack(spacing: 3) {
                ForEach(tokens.indices, id: \.self) { index in
                    if Self.isKey(tokens[index]) {
                        Text(tokens[index])
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 1))
                    } else {
                        Text(tokens[index])
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .fixedSize()
        } else {
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(accent)
                .fixedSize()
        }
    }

    private static let symbols: [String: String] = [
        "cmd": "⌘", "command": "⌘", "shift": "⇧", "option": "⌥", "opt": "⌥", "alt": "⌥",
        "ctrl": "⌃", "control": "⌃", "enter": "↩", "return": "↩", "tab": "⇥", "delete": "⌫",
        "backspace": "⌫", "escape": "esc", "space": "space", "пробел": "space",
        "up": "↑", "down": "↓", "left": "←", "right": "→",
    ]

    private static func symbol(_ token: String) -> String {
        symbols[token.lowercased()] ?? token
    }

    private static func isKey(_ token: String) -> Bool {
        if token.count == 1 { return token != "/" && token != "и" && token != "-" }
        if ["esc", "space"].contains(token.lowercased()) { return true }
        // F1...F12
        return token.count <= 3 && token.uppercased().hasPrefix("F") && Int(token.dropFirst()) != nil
    }
}

/// A note worth keeping in view: a shortcut, a value, a warning. "Title|text".
private struct Card: View {
    let text: String

    var body: some View {
        let parts = text.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        VStack(alignment: .leading, spacing: 4) {
            Text(parts.first ?? "")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(accent)
            if parts.count > 1 {
                Text(parts[1])
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: 270, alignment: .leading)
        .background(ink.opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
    }
}

/// One drawn mark with its comment. Draws itself in like a marker stroke.
private struct MarkView: View {
    let mark: Mark
    let screenSize: CGSize
    /// How far down the comment is moved so it does not sit on a neighbour's comment.
    var tagNudge: CGFloat = 0
    @State private var progress: CGFloat = 0
    @State private var ripple: CGFloat = 0

    /// Whether the comment is written out; in a crowd only the newest mark and the one under
    /// the pointer keep theirs, the rest shrink to a number.
    var showsLabel = true

    /// Lays out the comments of all marks together. Where they would sit on each other, as
    /// along a toolbar, the older ones give way to a number; what still collides steps down.
    static func tagLayout(for marks: [Mark], hovered: UUID?, in screenSize: CGSize) -> (nudges: [UUID: CGFloat], hidden: Set<UUID>) {
        let labelled = marks.filter { ($0.label ?? "").isEmpty == false && $0.hitArea != nil }
        let rects = labelled.map { mark -> CGRect in
            // Close enough to the real width of the capsule.
            let size = CGSize(width: min(300, CGFloat(mark.label!.count) * 8 + 40), height: 28)
            return CGRect(origin: MarkView(mark: mark, screenSize: screenSize).tagOrigin, size: size)
        }

        var hidden: Set<UUID> = []
        for (index, mark) in labelled.enumerated() where mark.id != labelled.last?.id && mark.id != hovered {
            let own = rects[index].insetBy(dx: -4, dy: -2)
            let isCrowded = labelled.indices.contains { other in
                other != index && (own.intersects(rects[other]) || own.intersects(labelled[other].hitArea!.insetBy(dx: -2, dy: -2)) && labelled[other].hitArea!.width < 80)
            }
            if isCrowded { hidden.insert(mark.id) }
        }

        var placed: [CGRect] = []
        var nudges: [UUID: CGFloat] = [:]
        for (index, mark) in labelled.enumerated() where !hidden.contains(mark.id) {
            var rect = rects[index]
            var nudge: CGFloat = 0
            while placed.contains(where: { $0.insetBy(dx: -4, dy: -2).intersects(rect) }) && nudge < 160 {
                nudge += 32
                rect.origin.y = rects[index].origin.y + nudge
            }
            placed.append(rect)
            nudges[mark.id] = nudge
        }
        return (nudges, hidden)
    }

    var body: some View {
        ZStack {
            switch mark.shape {
            case .box(let rect):
                let outline = RoundedRectangle(cornerRadius: min(9, rect.height / 3), style: .continuous)
                // Outline only, nothing painted over the element: a panel dashed, one control solid.
                let dash: [CGFloat] = isPanel(rect) ? [8, 6] : []
                ZStack {
                    outline.trim(from: 0, to: progress)
                        .stroke(ink.opacity(0.6), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, dash: dash))
                    outline.trim(from: 0, to: progress)
                        .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: dash))
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)

            case .highlight(let rect):
                // A marker swipe: grows from the left edge.
                // A whole panel gets a frame and a breath of colour, so its contents stay readable.
                let isPanel = rect.width * rect.height > 30_000
                let swipe = RoundedRectangle(cornerRadius: min(6, rect.height / 3), style: .continuous)
                swipe
                    .fill(color.opacity(isPanel ? 0.07 : 0.26))
                    .frame(width: rect.width * progress, height: rect.height)
                    .position(x: rect.minX + rect.width * progress / 2, y: rect.midY)
                if isPanel {
                    swipe
                        .stroke(color.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .opacity(progress)
                }

            case .point(let point):
                // A small square around the icon, with one ripple so the eye finds it.
                let square = RoundedRectangle(cornerRadius: 7, style: .continuous)
                square.stroke(color, lineWidth: 2)
                    .frame(width: 28 + 30 * ripple, height: 28 + 30 * ripple)
                    .opacity(0.7 * (1 - ripple))
                    .position(point)
                square.stroke(ink.opacity(0.6), lineWidth: 4.5)
                    .frame(width: 28, height: 28)
                    .scaleEffect(0.5 + 0.5 * progress)
                    .opacity(progress)
                    .position(point)
                square.stroke(color, lineWidth: 2)
                    .frame(width: 28, height: 28)
                    .scaleEffect(0.5 + 0.5 * progress)
                    .opacity(progress)
                    .position(point)

            case .circle(let rect):
                // Starts a little before the top and overshoots, like an oval drawn by hand.
                let oval = Ellipse()
                ZStack {
                    oval.trim(from: 0, to: progress * 1.0)
                        .stroke(ink.opacity(0.55), style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                    oval.trim(from: 0, to: progress * 1.0)
                        .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
                .frame(width: rect.width + 14, height: rect.height + 14)
                .rotationEffect(.degrees(-4))
                .position(x: rect.midX, y: rect.midY)

            case .line(let from, let to):
                let segment = Path { path in
                    path.move(to: from)
                    path.addLine(to: to)
                }
                segment.trim(from: 0, to: progress)
                    .stroke(ink.opacity(0.55), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
                segment.trim(from: 0, to: progress)
                    .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))

            case .card(let point):
                Card(text: mark.label ?? "")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .offset(
                        x: max(8, min(point.x, screenSize.width - 290)),
                        y: max(40, min(point.y, screenSize.height - 120)) + 8 * (1 - progress)
                    )
                    .opacity(progress)

            case .arrow(let from, let to):
                let arrow = ArrowLine(from: from, to: to)
                arrow.trim(from: 0, to: progress)
                    .stroke(ink.opacity(0.55), style: StrokeStyle(lineWidth: 6.5, lineCap: .round, lineJoin: .round))
                arrow.trim(from: 0, to: progress)
                    .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            }

            // A mark only outlines. Its words are said by the companion's bubble beside it.
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .opacity(0.94)
        .onAppear {
            withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.7)) { progress = 1 }
            withAnimation(.easeOut(duration: 1.1).delay(0.15)) { ripple = 1 }
        }
    }

    private var color: Color { palette[mark.color % palette.count] }

    private func isPanel(_ rect: CGRect) -> Bool {
        rect.width > 280 && rect.height > 130
    }

    private var isCard: Bool {
        if case .card = mark.shape { return true }
        return false
    }

    /// Top-left corner of the comment. Panels carry it inside their corner, so neighbours
    /// don't collide; small things carry it above, or below when there is no room.
    private var tagOrigin: CGPoint {
        let tagHeight: CGFloat = 28
        var origin: CGPoint
        switch mark.shape {
        case .box(let rect), .highlight(let rect):
            if isPanel(rect) {
                // Sits on the panel's top edge.
                origin = CGPoint(x: rect.minX + 12, y: rect.minY - tagHeight / 2)
            } else if rect.minY > tagHeight + 44 {
                origin = CGPoint(x: rect.minX, y: rect.minY - tagHeight - 6)
            } else {
                origin = CGPoint(x: rect.minX, y: rect.maxY + 8)
            }
        case .circle(let rect):
            origin = CGPoint(x: rect.minX, y: rect.minY > tagHeight + 54 ? rect.minY - tagHeight - 14 : rect.maxY + 16)
        case .point(let point):
            origin = CGPoint(x: point.x + 22, y: point.y > 90 ? point.y - 42 : point.y + 20)
        case .arrow(let from, _), .line(let from, _):
            origin = CGPoint(x: from.x - 10, y: from.y > 90 ? from.y - 40 : from.y + 14)
        case .card(let point):
            origin = point
        }
        origin.x = max(8, min(origin.x, screenSize.width - 310))
        origin.y = max(40, min(origin.y, screenSize.height - tagHeight - 8))
        return origin
    }
}

/// A slightly bowed line with an arrowhead, like one drawn by hand.
private struct ArrowLine: Shape {
    let from: CGPoint
    let to: CGPoint

    func path(in rect: CGRect) -> Path {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = max(hypot(dx, dy), 1)
        let bow = min(length * 0.12, 36)
        let control = CGPoint(x: (from.x + to.x) / 2 - dy / length * bow, y: (from.y + to.y) / 2 + dx / length * bow)
        let angle = atan2(to.y - control.y, to.x - control.x)
        func headPoint(_ offset: CGFloat) -> CGPoint {
            CGPoint(x: to.x - 17 * cos(angle + offset), y: to.y - 17 * sin(angle + offset))
        }

        var path = Path()
        path.move(to: from)
        path.addQuadCurve(to: to, control: control)
        path.move(to: headPoint(0.48))
        path.addLine(to: to)
        path.addLine(to: headPoint(-0.48))
        return path
    }
}
