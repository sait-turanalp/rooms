import AppKit
import RoomsCore

/// Switch rooms from outside: `open rooms://go/<name>`, `rooms://back`, `rooms://desk`.
/// Scripts, notification clicks and other tools use these; each goes through `inTurn`.
extension AppDelegate {
    /// The room before the current one; nil means everything was shown (no room).
    @MainActor static var previousRoomID: String?

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "rooms" { run(url) }
    }

    private func run(_ url: URL) {
        reloadRooms()  // rooms.json may have just been written by a script
        switch url.host {
        case "go":
            let name = String(url.path.dropFirst())
            guard let room = room(named: name) else { return Log.file("rooms://go: no room named \(name)") }
            inTurn { await self.walk(into: room) }
        case "back":
            if let id = Self.previousRoomID, let room = rooms.first(where: { $0.id == id }) {
                inTurn { await self.walk(into: room) }
            } else {
                showDesk()
            }
        case "desk":
            showDesk()
        default:
            Log.file("rooms://: unknown command \(url.host ?? "")")
        }
    }

    private func room(named name: String) -> Room? {
        let key = Matcher.fold(name)
        return rooms.first { $0.id == name || Matcher.fold($0.name) == key || $0.aliases.contains { Matcher.fold($0) == key } }
    }
}
