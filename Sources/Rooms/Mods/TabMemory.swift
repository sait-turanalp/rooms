import Foundation

/// Room tab memory: every minute Rooms runs the command in the `tabSaver` default
/// (for example scripts/room-tabs-save), which keeps the tabs of the rooms' browser windows.
/// A recipe then reopens a closed window with the tabs it last had, not its starting links.
/// Off unless `tabSaver` is set. The saver only reads windows; it never closes anything.
@MainActor
enum TabMemory {
    private static var timer: Timer?
    private static var saver: Process?

    static func start() {
        guard let command = UserDefaults.standard.string(forKey: "tabSaver"), !command.isEmpty else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { save(command) }
        }
        timer.tolerance = 10  // lets macOS batch this wake-up with others
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Log.file("tab memory on: every 60 s")
    }

    private static func save(_ command: String) {
        if saver?.isRunning == true { return }  // last minute's run is still going: skip this one
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]  // not a login shell: this runs every minute
        process.standardError = Recipes.errorLog()
        do {
            try process.run()
            saver = process
        } catch {
            Log.file("tab saver failed: \(error.localizedDescription)")
        }
    }
}
