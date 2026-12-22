import AppKit
import RoomsCore

/// Checks that let a room switch skip work that is already done.
extension WindowEngine {
    /// Every window took the frame it was sent to (terminals round to a character cell).
    func allInPlace(_ placements: [Placement]) -> Bool {
        placements.allSatisfy { p in
            guard let a = AX.frame(p.window.element) else { return false }
            return a.width <= p.rect.width + 4 && a.height <= p.rect.height + 4
                && abs(a.minX - p.rect.minX) <= 4 && abs(a.minY - p.rect.minY) <= 4
        }
    }

    /// Only a sliver of the window shows, on any display: it is still where it was parked.
    func isAway(_ win: LiveWindow, screens: [ScreenInfo]) -> Bool { Self.isAway(win.frame, screens: screens) }

    static func isAway(_ frame: CGRect, screens: [ScreenInfo]) -> Bool {
        screens.allSatisfy { screen in
            let seen = screen.visible.intersection(frame)
            return seen.isNull || seen.width <= 2 || seen.height <= 2
        }
    }
}
