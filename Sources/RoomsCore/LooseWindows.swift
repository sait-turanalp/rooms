import Foundation

/// Finder windows and the place each one was left in: a room (its id) or the desk. A place's list is written anew
/// every time it is left, so a window you closed there is simply not on it any more.
public struct LooseWindows: Codable, Equatable, Sendable {
    public static let desk = ""

    public struct Entry: Codable, Equatable, Sendable {
        /// nil: Finder has restarted since, and the window has to be opened again.
        public var id: UInt32?
        public var path: String?
        public var frame: CGRect
        public var inFront: Bool

        public init(id: UInt32?, path: String?, frame: CGRect, inFront: Bool) {
            self.id = id
            self.path = path
            self.frame = frame
            self.inFront = inFront
        }
    }

    public private(set) var places: [String: [Entry]] = [:]
    /// The Finder process the ids belong to.
    public private(set) var pid: Int32

    public init(pid: Int32 = 0) { self.pid = pid }

    /// Where a window belongs; one that was never left anywhere belongs to the desk.
    public func place(of id: UInt32) -> String {
        places.first { $0.value.contains { $0.id == id } }?.key ?? Self.desk
    }

    /// Drops windows that were closed. A window still waiting to be opened again stays.
    public mutating func keep(only alive: Set<UInt32>) {
        for key in places.keys { places[key]?.removeAll { $0.id.map { !alive.contains($0) } ?? false } }
    }

    /// `place` is being left with these windows on the screen.
    public mutating func leave(_ place: String, showing entries: [Entry]) {
        let ids = Set(entries.compactMap(\.id))
        for key in places.keys { places[key]?.removeAll { $0.id.map(ids.contains) ?? false } }
        places[place] = entries
    }

    /// Finder restarted, so the ids mean nothing now. A window it brought back itself is known by its folder;
    /// the others lose their id until `reopened`.
    public mutating func restarted(as pid: Int32, windows: [(id: UInt32, path: String?)]) {
        self.pid = pid
        var free = windows
        for key in places.keys.sorted() {
            places[key] = places[key]?.compactMap { entry in
                guard entry.path != nil else { return nil }
                var entry = entry
                entry.id = free.firstIndex { $0.path == entry.path }.map { free.remove(at: $0).id }
                return entry
            }
        }
    }

    public mutating func reopened(_ index: Int, in place: String, as id: UInt32) { places[place]?[index].id = id }

    public mutating func setPath(_ path: String?, of id: UInt32) {
        for key in places.keys { for i in places[key]!.indices where places[key]![i].id == id { places[key]![i].path = path } }
    }
}
