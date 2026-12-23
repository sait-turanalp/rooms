import AppKit
import RoomsCore

/// Finder windows stay with the place they were used in: leaving a room takes its Finder windows along, coming back
/// shows them again, in front if they were. One you closed stays closed. After a restart they open on the same folders.
@MainActor
final class FinderMemory {
    static let shared = FinderMemory()
    private static let bundleID = "com.apple.finder"
    private let file = URL.applicationSupportDirectory.appending(path: "Rooms/finder.json")
    private lazy var loose = (try? JSONDecoder().decode(LooseWindows.self, from: Data(contentsOf: file))) ?? LooseWindows()
    /// The place on the screen now; nil when windows of every place are out (after launch, after Show Everything).
    private var here: String?
    private var engine: WindowEngine!
    private var isRoom: (String) -> Bool = { _ in false }
    private var inTurn: (@escaping @MainActor () async -> Void) -> Void = { _ in }

    func start(_ engine: WindowEngine, isRoom: @escaping (String) -> Bool, inTurn: @escaping (@escaping @MainActor () async -> Void) -> Void) {
        (self.engine, self.isRoom, self.inTurn) = (engine, isRoom, inTurn)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            let click = NSEvent.mouseLocation
            MainActor.assumeIsolated { if id == Self.bundleID { FinderMemory.shared.activated(mouse: click) } }
        }
    }

    // MARK: Switching places

    /// Before anything moves: what is on the screen belongs to the place being left.
    func leave() {
        let windows = engine.inventory(only: Self.bundleID)
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first?.processIdentifier else { return }
        if pid != loose.pid { loose.restarted(as: pid, windows: windows.compactMap { w in w.windowID.map { ($0, folder(of: w)) } }) }
        loose.keep(only: Set(windows.compactMap(\.windowID)))
        guard let here else { return }
        let screens = ScreenInfo.all(), clear = uncovered(pid)
        let paths = Dictionary(loose.places.values.joined().compactMap { e in e.id.map { ($0, e.path) } }, uniquingKeysWith: { a, _ in a })
        loose.leave(here, showing: windows.compactMap { w in
            guard let id = w.windowID, !w.isMinimized, !engine.isAway(w, screens: screens) else { return nil }
            return .init(id: id, path: paths[id] ?? nil, frame: w.frame, inFront: clear.contains(id))
        })
    }

    /// The room a window was left in; nil for the desk's and for other apps' windows.
    func room(of win: LiveWindow) -> String? {
        guard win.bundleID == Self.bundleID, let id = win.windowID else { return nil }
        let place = loose.place(of: id)
        return isRoom(place) ? place : nil
    }

    /// The place is laid out. Folders are read and closed windows reopened after the switch, so neither slows it down.
    func arrived(at place: String?) {
        here = place
        guard let place else { return save() }
        inTurn { [self] in
            for (i, e) in (loose.places[place] ?? []).enumerated() where e.id == nil { await reopen(e, i, in: place) }
            for w in engine.inventory(only: Self.bundleID) { if let id = w.windowID { loose.setPath(folder(of: w), of: id) } }
            save()
        }
    }

    private func save() { try? JSONEncoder().encode(loose).write(to: file, options: .atomic) }

    /// Windows that were in front when the place was left are in front again.
    func bringForward() {
        guard let here else { return }
        let front = Set((loose.places[here] ?? []).filter(\.inFront).compactMap(\.id))
        let windows = engine.inventory(only: Self.bundleID).filter { $0.windowID.map(front.contains) ?? false }
        guard let app = windows.first?.app else { return }
        AX.setBool(AX.app(app.processIdentifier), kAXFrontmostAttribute, true)
        for w in windows.reversed() { AX.raise(w.element) }
        Log.file("  Finder: \(windows.count) in front again")
    }

    private func reopen(_ entry: LooseWindows.Entry, _ index: Int, in place: String) async {
        guard let path = entry.path, FileManager.default.fileExists(atPath: path) else { return }
        let before = Set(engine.inventory(only: Self.bundleID).compactMap(\.windowID))
        NSWorkspace.shared.open(URL(filePath: path))
        guard let win = await appeared(besides: before) else { return }
        AX.setFrame(win.element, Geometry.keptOnScreen(entry.frame, screens: ScreenInfo.all().map(\.frame)))
        if let id = win.windowID { loose.reopened(index, in: place, as: id) }
    }

    private func appeared(besides before: Set<CGWindowID>) async -> LiveWindow? {
        for _ in 0..<30 {
            try? await Task.sleep(for: .milliseconds(50))
            if let w = engine.inventory(only: Self.bundleID).first(where: { $0.windowID.map { !before.contains($0) } ?? false }) { return w }
        }
        return nil
    }

    // MARK: Asking for Finder while its windows are put away

    /// Finder counts a parked window as open, so its Dock icon would show nothing here: open a new window instead.
    /// Asked for in another way (Show in Finder, ⌘Tab), the window in focus comes here. A click on the desktop asks for nothing.
    private func activated(mouse: CGPoint) {
        let clicked = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) < 1 ? owner(at: mouse) : nil
        guard here != nil, clicked != Self.bundleID else { return }
        inTurn { [self] in
            let screens = ScreenInfo.all()
            var windows: [LiveWindow] = [], visible: [LiveWindow] = [], parked: LiveWindow?
            for _ in 0..<8 {   // Finder comes forward before its new window does: give that one time to appear
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID else { return }
                windows = engine.inventory(only: Self.bundleID)
                visible = windows.filter { !$0.isMinimized && !engine.isAway($0, screens: screens) }
                let focused: AXUIElement? = windows.first.flatMap { AX.attribute(AX.app($0.app.processIdentifier), kAXFocusedWindowAttribute) }
                parked = windows.first { w in !visible.contains { $0.windowID == w.windowID } && focused.map { CFEqual($0, w.element) } ?? false }
                if windows.isEmpty || (parked == nil && !visible.isEmpty) { return }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if clicked != "com.apple.dock" {
                guard let parked else { return }
                engine.unpark(parked)
                Log.file("Finder: a window asked for from here came along")
            } else if let window = visible.first {
                AX.setBool(window.element, kAXMainAttribute, true)
                AX.raise(window.element)
            } else {
                let before = Set(windows.compactMap(\.windowID))
                guard pressNewWindow(AX.app(windows[0].app.processIdentifier)), let win = await appeared(besides: before) else { return }
                if engine.isAway(win, screens: screens), let area = screens.first?.visible {
                    AX.setPosition(win.element, CGPoint(x: area.midX - win.frame.width / 2, y: area.midY - win.frame.height / 2))
                }
                Log.file("Finder: a new window here, the others belong elsewhere")
            }
        }
    }

    /// The app whose window, icon or desktop is under the pointer.
    private func owner(at point: CGPoint) -> String? {
        var hit: AXUIElement?, pid: pid_t = 0
        let y = (NSScreen.screens.first?.frame.maxY ?? 0) - point.y
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(y), &hit) == .success, let hit,
              AXUIElementGetPid(hit, &pid) == .success else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// File → New Finder Window, found by its shortcut so any language works.
    private func pressNewWindow(_ app: AXUIElement) -> Bool {
        guard let bar: AXUIElement = AX.attribute(app, kAXMenuBarAttribute) else { return false }
        for title in AX.elements(bar, kAXChildrenAttribute) {
            for item in AX.elements(title, kAXChildrenAttribute).flatMap({ AX.elements($0, kAXChildrenAttribute) }) {
                guard AX.attribute(item, kAXMenuItemCmdCharAttribute) == "N", AX.attribute(item, kAXMenuItemCmdModifiersAttribute) == 0 else { continue }
                return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    // MARK: Reading Finder

    /// The folder a window shows, from its path bar. With a file selected the bar runs on to the file, so walk back up
    /// to the name in the title. Nil when it isn't a folder (Recents, a search) or the bar is off.
    private func folder(of win: LiveWindow) -> String? {
        var queue = [(win.element, 0)], last: URL?
        for _ in 0..<400 where !queue.isEmpty {
            let (el, depth) = queue.removeFirst()
            let role: String? = AX.attribute(el, kAXRoleAttribute)
            if role == kAXStaticTextRole, let url: URL = AX.attribute(el, kAXURLAttribute) { last = url }
            if depth < 4, role != kAXOutlineRole, role != kAXTableRole, role != kAXBrowserRole {
                queue += AX.elements(el, kAXChildrenAttribute).prefix(24).map { ($0, depth + 1) }
            }
        }
        while let url = last, url.path != "/" {
            if FileManager.default.displayName(atPath: url.path) == win.title { return url.path }
            last = url.deletingLastPathComponent()
        }
        return nil
    }

    /// Finder windows with no other app's window lying over them.
    private func uncovered(_ pid: pid_t) -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var above: [CGRect] = [], clear = Set<CGWindowID>()
        for info in list where info[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = info[kCGWindowBounds as String], let r = CGRect(dictionaryRepresentation: bounds as! CFDictionary), r.width >= 100, r.height >= 60 else { continue }
            if info[kCGWindowOwnerPID as String] as? pid_t == pid, let id = info[kCGWindowNumber as String] as? CGWindowID {
                if !above.contains(where: { $0.intersects(r) }) { clear.insert(id) }
            } else { above.append(r) }
        }
        return clear
    }
}
