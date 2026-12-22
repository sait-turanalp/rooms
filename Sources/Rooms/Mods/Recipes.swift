import CoreGraphics
import Foundation
import RoomsCore

/// Room recipes: a window slot can carry `open`, a shell command that opens its window.
/// When a walk finds such a slot empty, the command runs and the walk waits for the window
/// like it waits for an app it just launched. Recipes only ever open windows.
enum Recipes {
    /// The window each recipe's slot was last seen in. Accessibility can't see windows in another
    /// Space (full screen); the window server can, so a window that still exists isn't opened twice.
    @MainActor private static var lastSeen: [String: CGWindowID] = [:]

    @MainActor static func saw(_ window: CGWindowID?, for slot: WindowSlot) {
        if let recipe = slot.open, let window { lastSeen[recipe] = window }
    }

    @MainActor private static func isStillOpen(_ recipe: String) -> Bool {
        guard let id = lastSeen[recipe],
              let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else { return false }
        return !info.isEmpty
    }

    /// Starts the recipe of every missing slot that has one. Returns the bundle IDs to wait for.
    @MainActor static func open(_ missing: [WindowSlot]) -> Set<String> {
        var started: Set<String> = []
        for slot in missing {
            guard let command = slot.open, !command.isEmpty else { continue }
            if isStillOpen(command) {
                Log.file("  \(slot.app ?? slot.bundleID): window is in another Space, not opened again")
                continue
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]  // login shell: the user's PATH
            process.standardError = errorLog()
            do {
                try process.run()
                started.insert(slot.bundleID)
                Log.file("  recipe started for \(slot.app ?? slot.bundleID)")
            } catch {
                Log.file("  recipe failed for \(slot.app ?? slot.bundleID): \(error.localizedDescription)")
            }
        }
        return started
    }

    /// Recipe errors go to ~/Library/Logs/Rooms/recipes.log, next to the main log.
    static func errorLog() -> FileHandle? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Rooms/recipes.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: url)
        handle?.seekToEndOfFile()
        return handle
    }
}

extension WindowEngine {
    /// Learning an arrangement (Remember, the split handle) rebuilds a room's slots from its live
    /// windows. A slot that had a recipe keeps it, and keeps its own name rather than the live
    /// title ("Kod docs", not "Kod docs - Google Chrome"), so it still finds and opens its window.
    func recipesSurvive(_ room: Room, windows wins: [LiveWindow], order: [Int], into learned: inout [WindowSlot]) {
        let slotOfWindow = Dictionary(SlotMatcher.assign(slots: room.windows, windows: wins.map(\.info), claimed: claimedWindows(room))
            .map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        for k in learned.indices where k < order.count {
            guard let s = slotOfWindow[order[k]], let recipe = room.windows[s].open else { continue }
            learned[k].open = recipe
            learned[k].title = room.windows[s].title
        }
    }
}
