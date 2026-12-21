import Foundation
import RoomsCore

/// Room recipes: a window slot can carry `open`, a shell command that opens its window.
/// When a walk finds such a slot empty, the command runs and the walk waits for the window
/// like it waits for an app it just launched. Recipes only ever open windows.
enum Recipes {
    /// Starts the recipe of every missing slot that has one. Returns the bundle IDs to wait for.
    static func open(_ missing: [WindowSlot]) -> Set<String> {
        var started: Set<String> = []
        for slot in missing {
            guard let command = slot.open, !command.isEmpty else { continue }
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
    private static func errorLog() -> FileHandle? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Rooms/recipes.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let handle = try? FileHandle(forWritingTo: url)
        handle?.seekToEndOfFile()
        return handle
    }
}
