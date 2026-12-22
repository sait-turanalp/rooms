import AppKit
import RoomsCore

/// The floating field: type a room's name, press Enter, walk in.
@MainActor
final class PaletteController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    // Supplied by the app.
    var rooms: () -> [Room] = { [] }
    var loadError: () -> String? = { nil }
    var recency: () -> [String: Date] = { [:] }
    var currentRoomID: () -> String? = { nil }
    var willShow: () -> Void = {}
    var onChoose: (Room) -> Void = { _ in }
    var onDesk: () -> Void = {}  // mod: desk row
    var onPreviewDesk: () -> Void = {}  // mod: desk row preview
    var onSave: (String) -> Void = { _ in }
    /// The selected room changed (nil: nothing to preview).
    var onPreview: (Room?) -> Void = { _ in }
    var onLayoutChange: (Room, LayoutKind) -> Void = { _, _ in }
    /// The next layout worth trying for a room (forward or back), skipping ones that
    /// don't fit; nil when only one layout fits on this screen.
    var nextLayout: (Room, Bool) -> LayoutKind? = { room, forward in forward ? room.layout.next : room.layout.previous }
    /// The room's layout on the display you're working on.
    var layoutFor: (Room) -> LayoutKind = { $0.layout }
    /// The room's direct key (1 means ⌃⌥1), and assigning one with ⌘1…9.
    var shortcutFor: (Room) -> Int? = { _ in nil }
    var onAssignShortcut: (Room, Int) -> Void = { _, _ in }
    var onRemember: (Room) -> Void = { _ in }
    var onDelete: (Room) -> Void = { _ in }
    /// Brings back the last deleted room; false when there's nothing to undo.
    var onUndoDelete: () -> Bool = { false }
    /// The palette closed without walking into a room.
    var onCancel: () -> Void = {}

    private enum Item {
        case room(Room)
        case save(String)
        case desk  // mod: the desk row (mod block at the end)
    }

    var isVisible: Bool { panel.isVisible }
    /// Where the panel is on screen (Cocoa coordinates), so previews can avoid it.
    var frame: CGRect? { panel.isVisible ? panel.frame : nil }

    private let width: CGFloat = 640
    private let maxRows = 30  // mod: was 7; the list scrolls now
    private let panel = PalettePanel()
    private let field = NSTextField()
    private let divider = NSBox()
    private let list = NSStackView()
    private let footerLeft = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    private var rows: [ResultRow] = []
    private var items: [Item] = []
    private var selected = 0
    private var topEdge: CGFloat = 0
    private var iconCache: [String: NSImage] = [:]

    override init() {
        super.init()
        build()
    }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        mouseAtShow = NSEvent.mouseLocation
        willShow()
        field.stringValue = ""
        update()
        position()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                panel.animator().alphaValue = 1
            }
        }
    }

    /// `keepPreview`: Enter was pressed, so the layout preview stays up while the
    /// windows move underneath it, then fades (the app hides it).
    func hide(keepPreview: Bool = false) {
        guard panel.isVisible, !isClosing else { return }
        isClosing = true
        panel.orderOut(nil)
        isClosing = false
        if !keepPreview { onCancel() }
    }

    private var isClosing = false
    private var mouseAtShow: NSPoint?

    /// Asks for the selected room's preview again (e.g. once the desk has been read).
    func refreshPreview() {
        guard panel.isVisible, selected < items.count else { return }
        if case .room(let room) = items[selected] { onPreview(room) }
        if case .desk = items[selected] { onPreviewDesk() }  // mod: desk row preview
    }

    // MARK: Building

    private func build() {
        panel.delegate = self
        panel.onCommandDelete = { [weak self] in
            guard let self, selected < items.count, case .room(let room) = items[selected] else { return }
            delete(room)
        }
        panel.onCommandZ = { [weak self] in
            guard let self, onUndoDelete() else { return }
            update(keepSelection: selected)
        }
        panel.onCommandS = { [weak self] in
            guard let self, selected < items.count, case .room(let room) = items[selected], !room.windows.isEmpty else { return }
            onRemember(room)
        }
        panel.onCommandDigit = { [weak self] n in
            guard let self, selected < items.count, case .room(let room) = items[selected] else { return }
            onAssignShortcut(room, n)
            update(keepSelection: selected)
        }

        // Field row
        let glyph = NSImageView(image: StatusIcon.doorway())
        glyph.contentTintColor = .secondaryLabelColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 24)
        field.placeholderString = "Go to a room"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityLabel("Room name")
        let fieldRow = NSStackView(views: [glyph, field])
        fieldRow.spacing = 12
        fieldRow.alignment = .centerY
        fieldRow.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        fieldRow.heightAnchor.constraint(equalToConstant: 56).isActive = true

        divider.boxType = .separator

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4

        // Footer
        footerLeft.font = .systemFont(ofSize: 12)
        footerLeft.textColor = .secondaryLabelColor
        let hints = NSTextField(labelWithString: "↵ Go    esc Close")
        hints.font = .systemFont(ofSize: 12)
        hints.textColor = .tertiaryLabelColor
        let footer = NSStackView(views: [footerLeft, NSView(), hints])
        footer.alignment = .centerY
        footer.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        footer.heightAnchor.constraint(equalToConstant: 32).isActive = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setViews([fieldRow, divider, listScroller, footer], in: .top)  // mod: the list scrolls
        footer.isHidden = true  // mod: shown only while it has a message (say)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [fieldRow, divider, listScroller, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])

        // One glass surface on macOS 26; a matching material before that.
        if let glass = Glass.surface(container) {
            panel.contentView = glass
            // Glass draws its own edge; the window's rectangular shadow would show behind the corners.
            panel.hasShadow = false
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 24
            material.layer?.masksToBounds = true
            container.translatesAutoresizingMaskIntoConstraints = false
            material.addSubview(container)
            NSLayoutConstraint.activate([
                container.leadingAnchor.constraint(equalTo: material.leadingAnchor),
                container.trailingAnchor.constraint(equalTo: material.trailingAnchor),
                container.topAnchor.constraint(equalTo: material.topAnchor),
                container.bottomAnchor.constraint(equalTo: material.bottomAnchor),
            ])
            panel.contentView = material
        }
    }

    // MARK: Results

    private func update(keepSelection: Int = 0) {
        let query = field.stringValue
        rows.forEach { $0.removeFromSuperview() }
        rows = []

        items = []
        if let error = loadError() {
            rows = [ResultRow(title: "rooms.json has a problem", detail: error, icons: [], accessory: nil, interactive: false)]
        } else {
            let all = rooms()
            let matches = Matcher.rank(query, rooms: all, recency: recency()).prefix(maxRows)
            let current = currentRoomID()
            if let desk = deskRow(query: query, hasRooms: !all.isEmpty, current: current) { items.append(.desk); rows.append(desk) }  // mod: desk row
            for match in matches {
                let room = match.room
                let index = rows.count
                // The icons already show which apps; the words stay short.
                let count = room.windows.isEmpty
                    ? (room.apps.isEmpty ? "No apps yet" : (room.apps.count == 1 ? "1 app" : "\(room.apps.count) apps"))
                    : (room.windows.count == 1 ? "1 window" : "\(room.windows.count) windows")
                let detail = [room.kind, count, agentStatus(room)].compactMap { $0 }.joined(separator: " · ")  // mod: agent status
                var bundles: [String] = []
                for id in room.windows.map(\.bundleID) + room.apps.map(\.bundleID) where !bundles.contains(id) { bundles.append(id) }
                items.append(.room(room))
                rows.append(ResultRow(title: room.name, detail: detail, icons: bundles.compactMap(icon),
                                      accessory: Optional([room.id == current ? "Current" : nil, shortcutFor(room).map { "⌃⌥\($0)" }]
                                          .compactMap { $0 }.joined(separator: "   ")).flatMap { $0.isEmpty ? nil : $0 }, interactive: true))
                rows[index].onDelete = { [weak self] in self?.delete(room) }
                rows[index].onEdit = { [weak self] in
                    self?.hide()
                    self?.onSave(room.name)
                }
            }

            // Any name can become a room: pick its windows. An existing name edits that room.
            let name = query.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty {
                let existing = all.first { Matcher.fold($0.name) == Matcher.fold(name) }
                    ?? matches.first.map(\.room).flatMap { $0.aliases.contains { Matcher.fold($0) == Matcher.fold(name) } ? $0 : nil }
                let symbol = NSImage(systemSymbolName: "plus.rectangle.on.rectangle", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
                items.append(.save(existing?.name ?? name))
                rows.append(ResultRow(
                    title: existing.map { "Choose windows for “\($0.name)”…" } ?? "New room “\(RoomTemplate.matching(name)?.name ?? name)”…",
                    detail: existing.map { _ in "Pick which open windows belong in it" }
                        ?? (RoomTemplate.matching(name) != nil ? "Template · starts with a description" : "Pick the open windows that belong in it"),
                    icons: symbol.map { [$0] } ?? [], accessory: nil, interactive: true))
            }
            if rows.isEmpty {
                rows = [ResultRow(title: "No rooms yet", detail: "Type a name to save this desk as a room", icons: [], accessory: nil, interactive: false)]
            }
        }

        for (i, row) in rows.enumerated() {
            // A panel opening under a resting cursor isn't a hover: only a mouse that moved picks a row.
            row.onHover = { [weak self] in if NSEvent.mouseLocation != self?.mouseAtShow { self?.select(i) } }
            row.onClick = { [weak self] in self?.select(i); self?.choose() }
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        fitList()  // mod: fixed height, scrolls past it
        selected = min(keepSelection, max(items.count - 1, 0))
        if keepSelection == 0, query.isEmpty, case .desk? = items.first, items.count > 1 { selected = 1 }  // mod: desk row sits above the usual first pick
        refreshSelection()
        resize()
    }

    private func select(_ i: Int) {
        guard i >= 0, i < items.count, i != selected || rows.first(where: \.isSelected) == nil else { return }
        selected = i
        refreshSelection()
    }

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        select((selected + delta + items.count) % items.count)
    }

    /// One click (or ⌘⌫) deletes; ⌘Z brings it back. Its windows are never touched.
    private func delete(_ room: Room) {
        onDelete(room)
        update(keepSelection: max(0, selected - 1))
        say("Deleted “\(room.name)”. Its windows stay open.    ⌘Z Undo")  // mod: footer only for messages
    }

    private func refreshSelection() {
        for (i, row) in rows.enumerated() { row.isSelected = (i == selected && !items.isEmpty) }
        scrollSelectionIntoView()  // mod: the list scrolls
        let room: Room? = if selected < items.count, case .room(let r) = items[selected] { r } else { nil }
        // mod: no footer hints (Spotlight-simple); the desk row previews the desk.
        if selected < items.count, case .desk = items[selected] { onPreviewDesk() } else { onPreview(room) }
    }

    /// Tab / Shift-Tab: try the next layout on the selected room, live.
    private func cycleLayout(forward: Bool) {
        guard selected < items.count, case .room(let room) = items[selected], !room.windows.isEmpty else { return }
        guard let kind = nextLayout(room, forward) else {
            // Say so, rather than Tab seeming to do nothing.
            say("Only one layout fits these windows on this screen.")  // mod
            NSSound.beep()
            return
        }
        onLayoutChange(room, kind)
        update(keepSelection: selected)
        say(kind.title)  // mod: Tab names the layout it switched to
    }

    func choose() {
        guard selected < items.count else { return }
        let item = items[selected]
        switch item {
        case .desk:
            hide(keepPreview: true)  // not a cancel: a desk peek must not walk back
            onDesk()
        case .room(let room):
            hide(keepPreview: true)
            onChoose(room)
        case .save(let name):
            hide()
            onSave(name)
        }
    }

    // MARK: Geometry

    private func position() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        topEdge = visible.maxY - visible.height * 0.2
        let height = panel.frame.height
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: topEdge - height, width: width, height: height), display: true)
    }

    private func resize() {
        stack.layoutSubtreeIfNeeded()
        let height = stack.fittingSize.height + 24
        let top = panel.isVisible ? panel.frame.maxY : (topEdge == 0 ? panel.frame.maxY : topEdge)
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: width, height: height), display: true)
    }

    // MARK: App info

    private func icon(_ bundleID: String) -> NSImage? {
        if let cached = iconCache[bundleID] { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: 24, height: 24)
        iconCache[bundleID] = image
        return image
    }

    // MARK: NSTextFieldDelegate / NSWindowDelegate

    func controlTextDidChange(_ obj: Notification) {
        // Don't filter mid-composition (dead keys, input methods).
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        update()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            move(1); return true
        case #selector(NSResponder.moveUp(_:)):
            move(-1); return true
        case #selector(NSResponder.insertTab(_:)):
            cycleLayout(forward: true); return true
        case #selector(NSResponder.insertBacktab(_:)):
            cycleLayout(forward: false); return true
        case #selector(NSResponder.insertNewline(_:)):
            choose(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(); return true
        default:
            return false
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if keepKey() { return }  // mod: desk peek
        hide()
    }

    // MARK: mod: desk peek

    private var keyHeldUntil = Date.distantPast

    /// Showing hidden apps makes one of them take the keyboard; for that moment the palette takes it back
    /// instead of closing. Afterwards a click outside closes it as usual.
    func holdKey(for seconds: TimeInterval) { keyHeldUntil = Date().addingTimeInterval(seconds) }

    private func keepKey() -> Bool {
        guard !isClosing, panel.isVisible, Date() < keyHeldUntil else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self, panel.isVisible, !panel.isKeyWindow else { return }
            panel.makeKeyAndOrderFront(nil)
        }
        return true
    }

    // MARK: mod: desk row and ⌥↓ / ⌥↑ (Mods/HoldSwitch.swift)

    /// The desk row's name: the `deskName` default, else "Desk".
    private static let deskName = UserDefaults.standard.string(forKey: "deskName") ?? "Desk"

    /// Every window visible, no room: on top when nothing is typed, or when the query fits its name.
    private func deskRow(query: String, hasRooms: Bool, current: String?) -> ResultRow? {
        let q = Matcher.fold(query).trimmingCharacters(in: .whitespaces)
        guard hasRooms, q.isEmpty || Matcher.fold(Self.deskName).hasPrefix(q) else { return nil }
        let symbol = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        return ResultRow(title: Self.deskName, detail: "Everything outside your rooms", icons: symbol.map { [$0] } ?? [],
                         accessory: current == nil ? "Current" : nil, interactive: true)
    }

    /// The room agent's state, one line its hooks write to Application Support/Rooms/status/<room name>.
    /// Older than 12 hours means the agent is gone, so nothing is shown.
    private func agentStatus(_ room: Room) -> String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Rooms/status/\(room.name.replacingOccurrences(of: "/", with: "-"))").path
        guard let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
              date.timeIntervalSinceNow > -12 * 3600,
              let line = (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines),
              !line.isEmpty else { return nil }
        return line
    }

    /// Opens with the row just below (step 1) or above (step -1) the one you're in selected.
    func show(step: Int) {
        show()
        guard !items.isEmpty else { return }
        let here = currentRoomID()
        let at = items.firstIndex {
            switch $0 {
            case .desk: return here == nil
            case .room(let room): return room.id == here
            case .save: return false
            }
        } ?? 0
        select((at + step + items.count) % items.count)
    }

    // MARK: mod: a footer that shows only for messages

    private var sayCount = 0

    /// Shows a short message under the list for a few seconds, then the footer folds away again.
    private func say(_ text: String) {
        footerLeft.stringValue = text
        footerLeft.superview?.isHidden = false
        resize()
        sayCount += 1
        let mine = sayCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, sayCount == mine else { return }
            footerLeft.superview?.isHidden = true
            resize()
        }
    }

    // MARK: mod: a list of fixed height that scrolls

    private lazy var listScroller: NSScrollView = makeListScroller()
    private var listHeight: NSLayoutConstraint?

    private func makeListScroller() -> NSScrollView {
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(list)
        let scroller = NSScrollView()
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = false  // the faded edge says there is more
        scroller.scrollerStyle = .overlay
        scroller.autohidesScrollers = true
        scroller.verticalScrollElasticity = .none  // no bounce
        scroller.automaticallyAdjustsContentInsets = false
        scroller.documentView = document
        let clip = scroller.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            list.topAnchor.constraint(equalTo: document.topAnchor),
            list.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        let height = scroller.heightAnchor.constraint(equalToConstant: 0)
        height.isActive = true
        listHeight = height
        scroller.wantsLayer = true
        clip.postsBoundsChangedNotifications = true
        scroller.postsFrameChangedNotifications = true
        for (name, object) in [(NSView.boundsDidChangeNotification, clip as NSView), (NSView.frameDidChangeNotification, scroller)] {
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateListFade() }
            }
        }
        return scroller
    }

    /// Four rows and half of the fifth show; the cut row says there's more below.
    private func fitList() {
        let row: CGFloat = 48, gap = list.spacing
        let content = rows.isEmpty ? 0 : CGFloat(rows.count) * row + CGFloat(rows.count - 1) * gap
        listHeight?.constant = min(content, 4 * (row + gap) + row / 2)
        guard listScroller.contentView.bounds.origin != .zero else { return }  // scrolling flashes the scroller
        listScroller.contentView.scroll(to: .zero)
        listScroller.reflectScrolledClipView(listScroller.contentView)
    }

    private func scrollSelectionIntoView() {
        guard selected < rows.count, !items.isEmpty else { return }
        stack.layoutSubtreeIfNeeded()
        rows[selected].scrollToVisible(rows[selected].bounds)
        updateListFade()
    }

    /// Fades the edge where more rows hide: the bottom while there's more below, the top once scrolled.
    private func updateListFade() {
        guard let layer = listScroller.layer else { return }
        let clip = listScroller.contentView
        let content = clip.documentView?.frame.height ?? 0
        let above = clip.bounds.minY > 1, below = clip.bounds.maxY < content - 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard above || below else { layer.mask = nil; return }
        let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
        let top: CGFloat = listScroller.isFlipped ? 0 : 1
        mask.startPoint = CGPoint(x: 0.5, y: top)
        mask.endPoint = CGPoint(x: 0.5, y: 1 - top)
        let edge = NSNumber(value: Double(min(40 / max(clip.bounds.height, 1), 0.3)))
        mask.colors = [above ? NSColor.clear.cgColor : NSColor.black.cgColor, NSColor.black.cgColor,
                       NSColor.black.cgColor, below ? NSColor.clear.cgColor : NSColor.black.cgColor]
        mask.locations = [0, edge, NSNumber(value: 1 - edge.doubleValue), 1]
        mask.frame = layer.bounds
        layer.mask = mask
    }
}

/// Top-down coordinates, so a short list sits at the top of its scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
