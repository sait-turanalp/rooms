import AppKit
import RoomsCore

/// A handle on the seam between the current room's windows. Hidden until the pointer rests
/// near the seam, then a small capsule; dragging it resizes the windows on both sides together,
/// snapping at ⅓, ½ and ⅔; a double-click evens them out; letting go remembers the new split.
/// Only while in a room, and only between that room's own windows.
@MainActor
final class SplitHandle {
    static let shared = SplitHandle()

    struct Pane {
        let element: AXUIElement
        var frame: CGRect      // AX coordinates (y down)
        let minimum: CGSize
    }

    struct Seam {
        let vertical: Bool                     // a vertical line, panes left and right of it
        var at: CGFloat                        // its x (vertical) or y, in AX coordinates
        var lo: CGFloat, hi: CGFloat           // how far it runs along the line
        var before: Set<Int>, after: Set<Int>  // panes left of (above) it and right of (below) it
    }

    private typealias Start = (mouse: CGPoint, at: CGFloat, frames: [Int: CGRect])

    private var panes: [Pane] = []
    private var seams: [Seam] = []
    private var windowsOfRoom: () -> [LiveWindow] = { [] }
    private var minimumOf: (String) -> CGSize = { _ in .zero }
    private var remember: () -> Void = {}
    private var room: String?
    private var monitor: Any?
    private var dwell: Timer?
    private var shown: Int?
    private var start: Start?
    private var snapped: CGFloat?
    private lazy var panel = HandlePanel(owner: self)

    func run(windows: @escaping () -> [LiveWindow], minimum: @escaping (String) -> CGSize, remember: @escaping () -> Void) {
        windowsOfRoom = windows
        minimumOf = minimum
        self.remember = remember
        // Rooms keeps the current room in its defaults: a change there means a walk or the desk.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.roomMayHaveChanged() }
        }
        roomMayHaveChanged()
    }

    // MARK: Which windows, which seams

    private func roomMayHaveChanged() {
        let now = UserDefaults.standard.string(forKey: "currentRoom")
        guard now != room else { return }
        room = now
        hide()
        guard now != nil else { stopWatching(); panes = []; seams = []; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reload() }
    }

    /// The room's windows are away for a moment (desk peek); `reload()` picks them up again.
    func pause() {
        hide()
        stopWatching()
        panes = []
        seams = []
    }

    func reload() {
        guard room != nil else { return }
        panes = windowsOfRoom().map { win in
            let m = minimumOf(win.bundleID)
            return Pane(element: win.element, frame: win.frame, minimum: CGSize(width: max(m.width, 240), height: max(m.height, 160)))
        }
        findSeams()
        if seams.isEmpty { stopWatching() } else { startWatching() }
    }

    /// Windows may have moved by hand: read their frames again (one call per window, cheap).
    private func refreshFrames() {
        for i in panes.indices { if let f = AX.frame(panes[i].element) { panes[i].frame = f } }
        findSeams()
    }

    /// Two windows that face each other across a gap make a seam; seams on the same line merge,
    /// so in Focus the big window's edge moves both windows of the right column.
    private func findSeams() {
        var found: [Seam] = []
        let reach = Tiler.gap + 8
        func add(_ vertical: Bool, _ at: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ a: Int, _ b: Int) {
            if let k = found.firstIndex(where: { $0.vertical == vertical && abs($0.at - at) <= 4 }) {
                found[k].lo = min(found[k].lo, lo)
                found[k].hi = max(found[k].hi, hi)
                found[k].before.insert(a)
                found[k].after.insert(b)
            } else {
                found.append(Seam(vertical: vertical, at: at, lo: lo, hi: hi, before: [a], after: [b]))
            }
        }
        for (i, a) in panes.enumerated() {
            for (j, b) in panes.enumerated() where i != j {
                let (A, B) = (a.frame, b.frame)
                if (-2...reach).contains(B.minX - A.maxX) {
                    let lo = max(A.minY, B.minY), hi = min(A.maxY, B.maxY)
                    if hi - lo > 40 { add(true, (A.maxX + B.minX) / 2, lo, hi, i, j) }
                }
                if (-2...reach).contains(B.minY - A.maxY) {
                    let lo = max(A.minX, B.minX), hi = min(A.maxX, B.maxX)
                    if hi - lo > 40 { add(false, (A.maxY + B.minY) / 2, lo, hi, i, j) }
                }
            }
        }
        seams = found
    }

    // MARK: Pointer

    private func startWatching() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp]) { [weak self] event in
            let released = event.type == .leftMouseUp
            MainActor.assumeIsolated { self?.pointerMoved(released: released) }
        }
    }

    private func stopWatching() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func pointerMoved(released: Bool) {
        if released { refreshFrames() }
        guard start == nil else { return }
        let p = Self.axPoint(NSEvent.mouseLocation)
        if let k = seamNear(p, within: 8) {
            if shown == k { panel.follow(seams[k], along: p); return }
            guard dwell == nil else { return }
            // Appear only once the pointer rests there, not whenever it passes by.
            dwell = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.dwell = nil
                    self.refreshFrames()
                    let p = SplitHandle.axPoint(NSEvent.mouseLocation)
                    if let k = self.seamNear(p, within: 10) { self.shown = k; self.panel.present(self.seams[k], along: p) }
                }
            }
        } else {
            dwell?.invalidate()
            dwell = nil
            if shown != nil, !panel.isMouseInside, seamNear(p, within: 28) == nil { hide() }
        }
    }

    fileprivate func pointerLeftHandle() { pointerMoved(released: false) }

    private func seamNear(_ p: CGPoint, within d: CGFloat) -> Int? {
        seams.indices.first { k in
            let s = seams[k]
            let (along, across) = s.vertical ? (p.y, p.x) : (p.x, p.y)
            return abs(across - s.at) <= d && along >= s.lo - 4 && along <= s.hi + 4
        }
    }

    private func hide() {
        shown = nil
        dwell?.invalidate()
        dwell = nil
        panel.dismiss()
    }

    /// Cocoa screen point (y up from the bottom of the main display) to AX (y down from its top).
    fileprivate static func axPoint(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
    }

    // MARK: Dragging

    // The pointer only sets `target`; a tick in step with the display glides `current` toward it,
    // so an uneven stream of pointer events still moves the windows evenly, one move per frame.
    private var target: CGFloat = 0
    private var current: CGFloat = 0
    private var applied: CGFloat = 0
    private var releasing = false
    private var link: CADisplayLink?
    private var stats = (frames: 0, began: 0.0)
    private var movers: [Int: PaneMover] = [:]

    fileprivate func beginDrag() {
        guard let k = shown else { return }
        let s = seams[k]
        var frames: [Int: CGRect] = [:]
        for i in s.before.union(s.after) { frames[i] = panes[i].frame }
        start = (Self.axPoint(NSEvent.mouseLocation), s.at, frames)
        (target, current, applied) = (s.at, s.at, s.at)
        snapped = nil
        releasing = false
        stats = (0, CACurrentMediaTime())
        movers = Dictionary(uniqueKeysWithValues: s.before.union(s.after).map { ($0, PaneMover(panes[$0].element)) })
        if link == nil {
            let l = NSScreen.main?.displayLink(target: LinkTarget { [weak self] in self?.tick() }, selector: #selector(LinkTarget.fire))
            l?.add(to: .main, forMode: .common)
            link = l
        }
    }

    fileprivate func drag() {
        guard let k = shown, let start else { return }
        let p = Self.axPoint(NSEvent.mouseLocation)
        let moved = seams[k].vertical ? p.x - start.mouse.x : p.y - start.mouse.y
        target = clamp(snap(start.at + moved, seams[k], start), seams[k], start)
    }

    fileprivate func endDrag() { drag(); releasing = true }  // last pointer position; the tick finishes once the edge settles

    fileprivate func evenOut() {
        guard let k = shown else { return }
        beginDrag()
        guard let begun = start else { return }
        let (lo, hi) = outer(seams[k], begun)
        target = clamp((lo + hi) / 2, seams[k], begun)
        releasing = true  // glides to the middle
    }

    private func tick() {
        guard let k = shown, let begun = start else { stopLink(); return }
        let gap = target - current
        current = abs(gap) < 0.5 ? target : current + gap * 0.45  // ~30 ms to catch up at 60 Hz
        seams[k].at = current
        if abs(current - applied) >= 0.5 {
            apply(current, seams[k], begun)
            stats.frames += 1
            applied = current
        }
        let p = Self.axPoint(NSEvent.mouseLocation)
        panel.follow(seams[k], along: p)
        guard releasing, current == target else { return }
        stopLink()
        finish(seams[k], from: begun)
    }

    private func finish(_ s: Seam, from begun: Start) {
        start = nil
        guard abs(s.at - begun.at) >= 1 else { return }  // a click, not a drag
        let seconds = max(CACurrentMediaTime() - stats.began, 0.001)
        let moves = movers.values.map { $0.settle() }  // the last frame has landed in every window
        movers = [:]
        Log.file(String(format: "split: %d → %d · %.2f s · %.0f frames/s · window moves/s: %@", Int(begun.at), Int(s.at),
                        seconds, Double(stats.frames) / seconds, moves.map { String(Int(Double($0) / seconds)) }.joined(separator: ", ")))
        refreshFrames()  // an app may have rounded or refused a size
        remember()
        let p = Self.axPoint(NSEvent.mouseLocation)
        if let n = seamNear(p, within: 14) { shown = n; panel.follow(seams[n], along: p) } else { hide() }
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    /// Moves the seam to `at`: panes before it change their far edge, panes after it their near one.
    private func apply(_ at: CGFloat, _ s: Seam, _ start: Start) {
        let d = at - start.at
        for i in s.before {
            guard var f = start.frames[i] else { continue }
            if s.vertical { f.size.width += d } else { f.size.height += d }
            movers[i]?.move(to: f, sizeOnly: true, sizeFirst: true)
            panes[i].frame = f
        }
        for i in s.after {
            guard var f = start.frames[i] else { continue }
            if s.vertical { f.origin.x += d; f.size.width -= d } else { f.origin.y += d; f.size.height -= d }
            movers[i]?.move(to: f, sizeOnly: false, sizeFirst: d > 0)
            panes[i].frame = f
        }
    }

    /// No pane gets smaller than its app allows (or than a usable minimum).
    private func clamp(_ at: CGFloat, _ s: Seam, _ start: Start) -> CGFloat {
        var lo = -CGFloat.infinity, hi = CGFloat.infinity
        for i in s.before {
            guard let f = start.frames[i] else { continue }
            lo = max(lo, start.at - ((s.vertical ? f.width : f.height) - (s.vertical ? panes[i].minimum.width : panes[i].minimum.height)))
        }
        for i in s.after {
            guard let f = start.frames[i] else { continue }
            hi = min(hi, start.at + ((s.vertical ? f.width : f.height) - (s.vertical ? panes[i].minimum.width : panes[i].minimum.height)))
        }
        return lo > hi ? start.at : min(max(at, lo), hi)
    }

    /// Sticks to a third, a half or two thirds of the space both sides share, with a tap on the trackpad.
    private func snap(_ at: CGFloat, _ s: Seam, _ start: Start) -> CGFloat {
        let (lo, hi) = outer(s, start)
        for t in [1.0 / 3, 0.5, 2.0 / 3] {
            let target = lo + (hi - lo) * t
            guard abs(at - target) <= 10 else { continue }
            if snapped != target { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            snapped = target
            return target
        }
        snapped = nil
        return at
    }

    private func outer(_ s: Seam, _ start: Start) -> (CGFloat, CGFloat) {
        let b = s.before.compactMap { start.frames[$0] }, a = s.after.compactMap { start.frames[$0] }
        return s.vertical
            ? (b.map(\.minX).min() ?? start.at, a.map(\.maxX).max() ?? start.at)
            : (b.map(\.minY).min() ?? start.at, a.map(\.maxY).max() ?? start.at)
    }
}

/// The capsule: a small panel that never takes focus.
private final class HandlePanel: NSPanel {
    weak var owner: SplitHandle?
    var dragging = false
    var isMouseInside = false
    private let pill = NSView()

    init(owner: SplitHandle) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 24, height: 72), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        self.owner = owner
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        alphaValue = 0
        let view = HandleView(panel: self)
        contentView = view
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 3
        pill.layer?.shadowColor = NSColor.black.cgColor
        pill.layer?.shadowOpacity = 0.35
        pill.layer?.shadowRadius = 3
        pill.layer?.shadowOffset = .zero
        view.addSubview(pill)
        emphasize(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func present(_ s: SplitHandle.Seam, along p: CGPoint) {
        let size = s.vertical ? NSSize(width: 24, height: 72) : NSSize(width: 72, height: 24)
        setContentSize(size)
        let pillSize = s.vertical ? NSSize(width: 6, height: 40) : NSSize(width: 40, height: 6)
        pill.frame = NSRect(x: (size.width - pillSize.width) / 2, y: (size.height - pillSize.height) / 2,
                            width: pillSize.width, height: pillSize.height)
        (contentView as? HandleView)?.vertical = s.vertical
        follow(s, along: p)
        orderFrontRegardless()
        fade(to: 1)
    }

    func dismiss() {
        guard isVisible else { return }
        fade(to: 0)
    }

    /// Sits on the seam, at the pointer's height (or across position), never past the seam's ends.
    func follow(_ s: SplitHandle.Seam, along p: CGPoint) {
        let size = frame.size
        let center = s.vertical
            ? CGPoint(x: s.at, y: min(max(p.y, s.lo + size.height / 2), s.hi - size.height / 2))
            : CGPoint(x: min(max(p.x, s.lo + size.width / 2), s.hi - size.width / 2), y: s.at)
        let top = NSScreen.screens.first?.frame.height ?? 0
        setFrameOrigin(NSPoint(x: center.x - size.width / 2, y: top - center.y - size.height / 2))
    }

    func emphasize(_ on: Bool) {
        pill.layer?.backgroundColor = NSColor.white.withAlphaComponent(on ? 0.95 : 0.7).cgColor
    }

    private func fade(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
            animator().alphaValue = alpha
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                if let self, self.alphaValue == 0 { self.orderOut(nil) }
            }
        })
    }
}

private final class HandleView: NSView {
    weak var panel: HandlePanel?
    var vertical = true

    init(panel: HandlePanel) {
        self.panel = panel
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }

    override func mouseEntered(with event: NSEvent) {
        panel?.isMouseInside = true
        panel?.emphasize(true)
        cursorUpdate(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        panel?.isMouseInside = false
        guard panel?.dragging != true else { return }
        panel?.emphasize(false)
        NSCursor.arrow.set()
        panel?.owner?.pointerLeftHandle()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { panel?.owner?.evenOut(); return }
        panel?.dragging = true
        panel?.owner?.beginDrag()
    }

    override func mouseDragged(with event: NSEvent) { panel?.owner?.drag() }

    override func mouseUp(with event: NSEvent) {
        guard panel?.dragging == true else { return }
        panel?.dragging = false
        panel?.owner?.endDrag()
        if panel?.isMouseInside != true { panel?.emphasize(false) }
    }
}

/// A display link needs an Objective-C target; this one just calls back.
private final class LinkTarget: NSObject {
    let callback: @MainActor () -> Void
    init(_ callback: @escaping @MainActor () -> Void) { self.callback = callback }
    @MainActor @objc func fire() { callback() }
}

/// Moves one window off the main thread, always to the newest frame asked for: a slow app skips
/// the frames it can't keep up with instead of queueing them, and windows on both sides of a seam
/// move in parallel rather than one after another.
private final class PaneMover: @unchecked Sendable {
    private let element: AXUIElement
    private let queue = DispatchQueue(label: "rooms.split.pane", qos: .userInteractive)
    private let lock = NSLock()
    private var pending: (frame: CGRect, sizeOnly: Bool, sizeFirst: Bool)?
    private var running = false
    private var done = 0

    init(_ element: AXUIElement) { self.element = element }

    func move(to frame: CGRect, sizeOnly: Bool, sizeFirst: Bool) {
        lock.lock()
        pending = (frame, sizeOnly, sizeFirst)
        let kick = !running
        running = true
        lock.unlock()
        if kick { queue.async { self.drain() } }
    }

    /// Waits until the last move has landed; returns how many moves were made.
    func settle() -> Int {
        queue.sync {}
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    private func drain() {
        while true {
            lock.lock()
            guard let job = pending else { running = false; lock.unlock(); return }
            pending = nil
            lock.unlock()
            // Shrinking: size first, so the window never pokes past the screen edge; growing: move first.
            if job.sizeOnly { AX.setSize(element, job.frame.size) }
            else if job.sizeFirst { AX.setSize(element, job.frame.size); AX.setPosition(element, job.frame.origin) }
            else { AX.setPosition(element, job.frame.origin); AX.setSize(element, job.frame.size) }
            lock.lock()
            done += 1
            lock.unlock()
        }
    }
}
