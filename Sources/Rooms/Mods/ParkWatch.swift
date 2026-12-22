import AppKit

/// Keeps parked windows parked. When a full-screen Space comes to the front, macOS decides the screen has
/// changed and pulls some apps' parked windows (Chrome's) fully onto the desk, wherever they were parked.
/// It does so once, about 0.6 s in, while the desk is out of sight. Each parked window is therefore watched,
/// and sent back the moment it is moved, so nothing is there when the desk returns.
@MainActor
final class ParkWatch {
    static let shared = ParkWatch()

    private struct Held { let element: AXUIElement; let pid: pid_t; let origin: CGPoint; var pulls: [Date] = [] }
    private var held: [CGWindowID: Held] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    /// Runs a check in Rooms' own queue, so it never cuts into a room being laid out. Set at launch.
    var inTurn: (@escaping @MainActor () async -> Void) -> Void = { _ in }
    /// Whether Rooms still wants this window parked (it has a way back on record).
    var isParked: (CGWindowID) -> Bool = { _ in false }

    func hold(_ id: CGWindowID, _ win: LiveWindow, at origin: CGPoint) {
        let pid = win.app.processIdentifier
        if let h = held[id], CFEqual(h.element, win.element), h.origin == origin { return }
        guard let observer = observers[pid] ?? makeObserver(pid) else { return }
        held[id] = Held(element: win.element, pid: pid, origin: origin)
        AXObserverAddNotification(observer, win.element, kAXWindowMovedNotification as CFString, UnsafeMutableRawPointer(bitPattern: UInt(id)))
    }

    private func makeObserver(_ pid: pid_t) -> AXObserver? {
        var made: AXObserver?
        let moved: AXObserverCallback = { _, _, _, info in
            let id = CGWindowID(UInt(bitPattern: info))
            MainActor.assumeIsolated { ParkWatch.shared.moved(id) }
        }
        guard AXObserverCreate(pid, moved, &made) == .success, let made else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        observers[pid] = made
        return made
    }

    private func moved(_ id: CGWindowID) {
        inTurn { [self] in
            guard var h = held[id] else { return }
            guard isParked(id) else { return release(id) }
            guard let frame = AX.frame(h.element), !WindowEngine.isAway(frame, screens: ScreenInfo.all()) else { return }
            // Something that insists (more than 5 pulls in 3 s) wins: no tug of war.
            h.pulls = h.pulls.filter { $0.timeIntervalSinceNow > -3 } + [Date()]
            held[id] = h
            guard h.pulls.count <= 5 else { return Log.file("Parked window kept coming back, left where it is") }
            AX.setPosition(h.element, h.origin)
            Log.file("Parked window was pulled onto the screen, sent back at once")
        }
    }

    private func release(_ id: CGWindowID) {
        guard let h = held.removeValue(forKey: id) else { return }
        if let o = observers[h.pid] { AXObserverRemoveNotification(o, h.element, kAXWindowMovedNotification as CFString) }
    }
}
