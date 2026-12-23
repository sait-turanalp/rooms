import Foundation
import Testing
@testable import RoomsCore

private let frame = FractionalFrame(x: 0, y: 0, w: 1, h: 1)

@Test func recipeSlotNeverTakesAStrayWindow() {
    var slot = WindowSlot(bundleID: "chrome", title: "Work links", frame: frame)
    slot.open = "open-it"
    let stray = WindowInfo(bundleID: "chrome", title: "Something else", windowID: 7)
    #expect(SlotMatcher.assign(slots: [slot], windows: [stray]).isEmpty)
    // Without a recipe the same slot falls back to any window of the app.
    slot.open = nil
    #expect(SlotMatcher.assign(slots: [slot], windows: [stray]) == [0: 0])
}

@Test func shortNamesSharingTheirFirstLettersStayApart() {
    var slot = WindowSlot(bundleID: "ghostty", title: "Notebook", frame: FractionalFrame(x: 0, y: 0, w: 1, h: 1))
    slot.open = "room-ghostty"
    let other = WindowInfo(bundleID: "ghostty", title: "Nova", windowID: 7)
    #expect(SlotMatcher.assign(slots: [slot], windows: [other]).isEmpty)
}

@Test func recipeSlotStillFindsItsNamedWindow() {
    var slot = WindowSlot(bundleID: "chrome", title: "Work links", frame: frame)
    slot.open = "open-it"
    let wins = [WindowInfo(bundleID: "chrome", title: "Something else", windowID: 7),
                WindowInfo(bundleID: "chrome", title: "Work links - Google Chrome", windowID: 8)]
    #expect(SlotMatcher.assign(slots: [slot], windows: wins) == [0: 1])
}

@Test func recipeRoundTripsAndStaysOptional() throws {
    var slot = WindowSlot(bundleID: "chrome", title: "Work links", frame: frame)
    slot.open = "open-it"
    let back = try JSONDecoder().decode(WindowSlot.self, from: JSONEncoder().encode(slot))
    #expect(back.open == "open-it")
    let plain = try JSONDecoder().decode(WindowSlot.self, from: JSONEncoder().encode(WindowSlot(bundleID: "x", title: "y", frame: frame)))
    #expect(plain.open == nil)
}
