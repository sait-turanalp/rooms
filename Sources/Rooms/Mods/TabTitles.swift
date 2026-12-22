import AppKit

/// A window with native tabs (Ghostty) takes the title of the tab in front. When a room's own tab is
/// behind another one, the window must still count as the room's, or the recipe would open a second one.
@MainActor
enum TabTitles {
    /// The names recipes give their windows; set when rooms are loaded.
    static var roomNames: Set<String> = []

    /// `title`, or the name of a room's tab hiding behind it.
    static func title(of window: AXUIElement, shown title: String) -> String {
        guard !roomNames.isEmpty, !roomNames.contains(title) else { return title }
        guard let group = AX.elements(window, kAXChildrenAttribute).first(where: { AX.attribute($0, kAXRoleAttribute) as String? == kAXTabGroupRole }) else { return title }
        for tab in AX.elements(group, kAXTabsAttribute) {
            if let name: String = AX.attribute(tab, kAXTitleAttribute), roomNames.contains(name) { return name }
        }
        return title
    }
}
