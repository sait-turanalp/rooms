import AppKit
import RoomsCore

/// The desk ("Masa"): every app shown and every other window back where it was, but the
/// rooms' own windows stay parked, so the desk never fills up with them. "Show Everything"
/// in the menu still brings back every window, rooms' included.
extension WindowEngine {
    func restoreDesk(keeping rooms: [Room]) {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.isHidden {
            show(app)
        }
        let windows = inventory()
        let roomWindows = roomWindows(in: windows, rooms: rooms)
        let screens = ScreenInfo.all()
        for (i, win) in windows.enumerated() {
            if roomWindows.contains(i) { _ = park(win, screens: screens) } else { unpark(win) }
        }
        _ = saveLedger()
        Log.file("Desk: \(roomWindows.count) room windows kept away, the rest shown")
    }

    /// Indices of the windows that belong to a room. Only sure matches: a recipe's own named
    /// window, or the very window a room remembers by id.
    func roomWindows(in windows: [LiveWindow], rooms: [Room]) -> Set<Int> {
        var found = Set<Int>()
        for room in rooms {
            for (s, w) in SlotMatcher.assign(slots: room.windows, windows: windows.map(\.info), claimed: []) {
                let slot = room.windows[s]
                if slot.open != nil || (slot.windowID != nil && slot.windowID == windows[w].windowID) { found.insert(w) }
            }
        }
        return found
    }

    /// What the desk will look like: the windows outside rooms, a parked one at its way back,
    /// ordered back to front so the cards overlap as the windows will.
    func deskLayout(in windows: [LiveWindow], rooms: [Room]) -> [(window: LiveWindow, rect: CGRect)] {
        let skip = roomWindows(in: windows, rooms: rooms)
        let screens = ScreenInfo.all().map(\.frame)
        let order = frontToBackOrder()
        let rank = { (w: LiveWindow) in w.windowID.flatMap { order[$0] } ?? .max }
        return windows.enumerated().compactMap { i, win -> (window: LiveWindow, rect: CGRect)? in
            guard !skip.contains(i), !win.isMinimized else { return nil }
            let rect = win.windowID.flatMap { ledger.entries[$0]?.savedFrame } ?? win.frame
            return screens.contains { $0.intersects(rect) } ? (win, rect) : nil
        }.sorted { rank($0.window) > rank($1.window) }
    }
}
