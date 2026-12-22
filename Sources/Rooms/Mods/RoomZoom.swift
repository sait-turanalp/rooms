import AppKit
import RoomsCore

/// In a room, the green button fills the room's area with the window, over the others, instead of
/// making it full screen (which leaves the room for a Space of its own). Green again puts it back.
/// ⌥-click makes it full screen for real, and outside rooms the button is left alone.
@MainActor
final class RoomZoom {
    static let shared = RoomZoom()

    private var tap: GreenButtonTap?
    private var room: String?
    /// Where each zoomed window came from.
    private var zoomed: [CGWindowID: (element: AXUIElement, from: CGRect)] = [:]
    private var fullScreen: AXUIElement?
    private var inTurn: (@escaping @MainActor () async -> Void) -> Void = { _ in }
    private var putRoomBack: () -> Void = {}
    private var tidyDesk: () -> Void = {}

    func run(inTurn: @escaping (@escaping @MainActor () async -> Void) -> Void, putRoomBack: @escaping () -> Void, tidyDesk: @escaping () -> Void) {
        self.inTurn = inTurn
        self.tidyDesk = tidyDesk
        self.putRoomBack = putRoomBack
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.roomMayHaveChanged() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spaceChanged() }
        }
        roomMayHaveChanged()
    }

    private func roomMayHaveChanged() {
        let now = UserDefaults.standard.string(forKey: "currentRoom")
        guard now != room else { return }
        room = now
        zoomed = [:]  // the room being entered lays its windows out itself
        fullScreen = nil
        if tap == nil, now != nil, AX.isTrusted {
            tap = GreenButtonTap { element, fullScreen in
                DispatchQueue.main.async { MainActor.assumeIsolated { RoomZoom.shared.clicked(element.value, fullScreen: fullScreen) } }
            }
        }
        tap?.setEnabled(now != nil)
    }

    private func clicked(_ window: AXUIElement, fullScreen: Bool) {
        inTurn { [unowned self] in
            if fullScreen {
                self.fullScreen = window
                AX.setBool(window, "AXFullScreen", true)
            } else { toggle(window) }
        }
    }

    private func toggle(_ window: AXUIElement) {
        guard room != nil, let id = AX.windowID(window), let frame = AX.frame(window) else { return }
        let screens = ScreenInfo.all()
        guard !screens.isEmpty else { return }
        let area = Tiler.inset(screens[Geometry.bestScreen(for: frame, among: screens.map(\.frame)) ?? 0].visible)
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        NSRunningApplication(processIdentifier: pid)?.activate()
        AX.raise(window)
        if Self.close(frame, area) {
            guard let from = zoomed.removeValue(forKey: id)?.from else { return }  // alone in the room: it fills it already
            AX.setFrame(window, from)
            Log.file("Zoom: back")
        } else {
            zoomed[id] = (window, frame)
            AX.setFrame(window, area)
            Log.file("Zoom: fills the room")
        }
        if zoomed.isEmpty { SplitHandle.shared.reload() } else { SplitHandle.shared.pause() }
    }

    /// Before the arrangement is remembered: a zoomed window counts at the place it came from.
    func restoreAll() {
        guard !zoomed.isEmpty else { return }
        for (_, z) in zoomed { AX.setFrame(z.element, z.from) }
        zoomed = [:]
        SplitHandle.shared.reload()
    }

    /// From a full-screen Space the other windows can't be seen: a switch would take them for closed and
    /// open them again. So before windows are laid out, full screen ends.
    func leaveFullScreen() async {
        guard let window = fullScreenWindow() ?? fullScreen else { return }
        fullScreen = nil
        guard AX.attribute(window, "AXFullScreen") as Bool? == true else { return }
        AX.setBool(window, "AXFullScreen", false)
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(100))
            if AX.attribute(window, "AXFullScreen") as Bool? != true { break }
        }
        try? await Task.sleep(for: .milliseconds(700))  // the Space's slide back
        Log.file("Left full screen first")
    }

    var isFullScreen: Bool { fullScreenWindow() != nil }

    /// The front app's full-screen window, if this Space is one. Its focused window can be a toolbar, so look at all.
    private func fullScreenWindow() -> AXUIElement? {
        guard AX.isTrusted, let app = NSWorkspace.shared.frontmostApplication, app != .current else { return nil }
        return AX.elements(AX.app(app.processIdentifier), kAXWindowsAttribute).first { AX.attribute($0, "AXFullScreen") as Bool? == true }
    }

    /// Real full screen (⌥-click, ⌃⌘F, a video) disturbs the room; lay it out again once it ends.
    private func spaceChanged() {
        guard let entered = room else { return deskSpaceChanged() }
        // The answer is only right once the Space has stopped sliding.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, room == entered else { return }
            guard let was = fullScreen else { fullScreen = fullScreenWindow(); return }
            guard AX.attribute(was, "AXFullScreen") as Bool? != true else { return }  // only swiped away from
            fullScreen = nil
            putRoomBack()
        }
    }

    /// On the desk there is no layout to redo, only parked windows that full screen brought back.
    /// Looked at twice: Chrome sometimes moves them only after the Space has settled.
    private func deskSpaceChanged() {
        for wait in [0.8, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, room == nil, fullScreenWindow() == nil else { return }
                tidyDesk()
            }
        }
    }

    /// Terminals resize in character steps, so "fills the area" allows a cell's worth.
    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 4 && abs(a.minY - b.minY) <= 4 && abs(a.width - b.width) <= 24 && abs(a.height - b.height) <= 24
    }
}

/// AXUIElement is an immutable, thread-safe reference; this lets one cross threads.
struct SendableElement: @unchecked Sendable { let value: AXUIElement }

/// Takes clicks on green buttons. It runs on its own thread: every click on the Mac passes through
/// here, and must never wait for Rooms' main thread while that moves windows.
private final class GreenButtonTap: @unchecked Sendable {
    private let onClick: @Sendable (SendableElement, _ fullScreen: Bool) -> Void
    private var port: CFMachPort?
    // Used on the tap's thread only.
    private var pressed: (window: SendableElement, button: CGRect)?

    init?(onClick: @escaping @Sendable (SendableElement, _ fullScreen: Bool) -> Void) {
        self.onClick = onClick
        let mask: CGEventMask = 1 << CGEventType.leftMouseDown.rawValue | 1 << CGEventType.leftMouseUp.rawValue
        port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                let me = Unmanaged<GreenButtonTap>.fromOpaque(info!).takeUnretainedValue()
                return me.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())  // lives as long as the app
        guard port != nil else { return nil }
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func setEnabled(_ on: Bool) { if let port { CGEvent.tapEnable(tap: port, enable: on) } }

    /// True when the event is ours and the app must not see it.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout:
            setEnabled(true)
            return false
        case .leftMouseDown:
            pressed = nil
            guard event.flags.isDisjoint(with: [.maskCommand, .maskControl]), let corner = nearCorner(event.location) else { return false }
            pressed = greenButton(at: event.location, pid: corner.pid, bounds: corner.bounds)
            return pressed != nil
        case .leftMouseUp:
            guard let p = pressed else { return false }
            pressed = nil
            if p.button.insetBy(dx: -4, dy: -4).contains(event.location) { onClick(p.window, event.flags.contains(.maskAlternate)) }
            return true
        default:
            return false
        }
    }

    /// Cheap test first: is this the top-left corner of the frontmost window under the pointer?
    private func nearCorner(_ p: CGPoint) -> (pid: pid_t, bounds: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where w[kCGWindowLayer as String] as? Int == 0 {
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.contains(p) else { continue }
            guard p.x - r.minX < 110, p.y - r.minY < 60, let pid = w[kCGWindowOwnerPID as String] as? pid_t else { return nil }
            return (pid, r)
        }
        return nil
    }

    /// What is under the pointer is one quick question, but the answer can be wrong while macOS shows
    /// its tiling menu there or the app is busy; then the app's windows are asked for their buttons.
    private func greenButton(at p: CGPoint, pid: pid_t, bounds: CGRect) -> (SendableElement, CGRect)? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, let hit,
           let subrole: String = AX.attribute(hit, kAXSubroleAttribute), subrole == "AXFullScreenButton" || subrole == kAXZoomButtonSubrole,
           let window: AXUIElement = AX.attribute(hit, kAXWindowAttribute), let frame = AX.frame(hit) {
            return AX.attribute(window, "AXFullScreen") as Bool? == true ? nil : (SendableElement(value: window), frame)
        }
        let app = AX.app(pid)
        for _ in 0..<2 {  // a busy app can miss the first question
            for window in AX.elements(app, kAXWindowsAttribute) {
                guard let f = AX.frame(window), abs(f.minX - bounds.minX) < 3, abs(f.minY - bounds.minY) < 3, abs(f.width - bounds.width) < 3,
                      let button: AXUIElement = AX.attribute(window, "AXFullScreenButton") ?? AX.attribute(window, kAXZoomButtonAttribute),
                      let frame = AX.frame(button) else { continue }
                guard frame.insetBy(dx: -3, dy: -3).contains(p), AX.attribute(window, "AXFullScreen") as Bool? != true else { return nil }
                return (SendableElement(value: window), frame)
            }
        }
        return nil
    }
}
