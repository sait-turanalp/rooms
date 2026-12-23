import Foundation
import Testing
@testable import RoomsCore

private func entry(_ id: UInt32?, _ path: String? = nil) -> LooseWindows.Entry {
    .init(id: id, path: path, frame: CGRect(x: 0, y: 0, width: 400, height: 300), inFront: true)
}

@Test func aWindowStaysWithThePlaceItWasLeftIn() {
    var loose = LooseWindows(pid: 1)
    #expect(loose.place(of: 7) == LooseWindows.desk)
    loose.leave("music", showing: [entry(7)])
    #expect(loose.place(of: 7) == "music")
    // Used in another room since then: it moved there.
    loose.leave("code", showing: [entry(7), entry(8)])
    #expect(loose.place(of: 7) == "code")
    #expect(loose.places["music"] == [])
}

@Test func aClosedWindowStaysClosed() {
    var loose = LooseWindows(pid: 1)
    loose.leave("music", showing: [entry(7), entry(8)])
    loose.leave("music", showing: [entry(8)])
    #expect(loose.places["music"] == [entry(8)])
    loose.keep(only: [9])
    #expect(loose.places["music"] == [])
}

@Test func afterARestartWindowsAreKnownByTheirFolder() {
    var loose = LooseWindows(pid: 1)
    loose.leave("music", showing: [entry(7, "/a"), entry(8, "/b"), entry(9)])
    loose.restarted(as: 2, windows: [(id: 70, path: "/a"), (id: 71, path: "/c")])
    // /a came back by itself, /b must be opened, and a window without a folder is given up.
    #expect(loose.places["music"] == [entry(70, "/a"), entry(nil, "/b")])
    loose.keep(only: [70, 71])
    #expect(loose.places["music"]?.count == 2)
    loose.reopened(1, in: "music", as: 80)
    #expect(loose.place(of: 80) == "music")
    #expect(loose.place(of: 71) == LooseWindows.desk)
}
