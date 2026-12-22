import CoreGraphics
import Testing
@testable import RoomsCore

// `Tiler.edge` is global, so this checks the geometry without changing it for the other suites.
@Test func insetFallsBackToTheGap() {
    let area = CGRect(x: 0, y: 33, width: 1470, height: 845)
    #expect(Tiler.edge == nil)
    #expect(Tiler.inset(area, gap: 4) == area.insetBy(dx: 4, dy: 4))
}
