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

    /// Chrome pulls its own parked windows back onto the screen when one of its windows goes in or out of
    /// full screen (a video), so on the desk they pile up. Send back only what Rooms itself had parked.
    func sendBack(keeping rooms: [Room]) {
        let windows = inventory()
        let screens = ScreenInfo.all()
        let strays = roomWindows(in: windows, rooms: rooms).map { windows[$0] }.filter { win in
            win.windowID.map { ledger.entries[$0] != nil } == true && !win.isMinimized && !isAway(win, screens: screens)
        }
        guard !strays.isEmpty else { return }
        for win in strays { _ = park(win, screens: screens) }
        Log.file("Desk: \(strays.count) parked windows had come back on screen, sent away again")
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
}
