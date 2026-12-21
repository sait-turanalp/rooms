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
        var roomWindows = Set<Int>()
        for room in rooms {
            for (s, w) in SlotMatcher.assign(slots: room.windows, windows: windows.map(\.info), claimed: []) {
                // Only sure matches: a recipe's own named window, or the very window the room remembers.
                let slot = room.windows[s]
                if slot.open != nil || (slot.windowID != nil && slot.windowID == windows[w].windowID) { roomWindows.insert(w) }
            }
        }
        let screens = ScreenInfo.all()
        for (i, win) in windows.enumerated() {
            if roomWindows.contains(i) { _ = park(win, screens: screens) } else { unpark(win) }
        }
        _ = saveLedger()
        Log.file("Desk: \(roomWindows.count) room windows kept away, the rest shown")
    }
}
