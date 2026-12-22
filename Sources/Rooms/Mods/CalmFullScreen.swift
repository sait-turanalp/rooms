import AppKit

/// Keeps macOS from pulling parked windows onto the desk when their app goes full screen (a video).
/// The pull is AppKit's, inside that app: whenever the system UI mode or the menu bar's height changes, it
/// places all of the app's windows anew, fully on the screen. Two halves keep both numbers steady:
/// - the mode, by a hidden default of the app, read when it starts:
///   `defaults write com.google.Chrome NSScreenConfigurationForcesNormalAggregateUIMode -bool true`
/// - the height, here: the menu bar counts as shown while the app looks, in the first moments of a full-screen
///   Space. It is transparent meanwhile, so it never shows over the video.
/// ParkWatch stays behind this, for apps without that default.
@MainActor
enum CalmFullScreen {
    private static var turn = 0

    static func start() {
        guard let bar = MenuBar() else { return Log.file("Full screen: the menu bar can't be held on this macOS") }
        bar.release()  // it outlives us: left held if Rooms died in the middle
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { spaceChanged(bar) }
        }
    }

    private static func spaceChanged(_ bar: MenuBar) {
        turn += 1
        guard bar.isFullScreen, ParkWatch.shared.hasParked else { return bar.release() }
        bar.hold()
        // The app looks 0.04 to 0.65 s after the Space arrives; the rest is for a busy Mac.
        later(2, bar) { bar.letGo(); settle(bar) }
    }

    /// The bar turns opaque again only once it is really gone, or when the pointer is up there asking for it.
    private static func settle(_ bar: MenuBar) {
        if !bar.isShown || CGEvent(source: nil).map({ $0.location.y < 40 }) == true { return bar.release() }
        later(0.1, bar) { settle(bar) }
    }

    private static func later(_ seconds: Double, _ bar: MenuBar, _ work: @escaping @MainActor () -> Void) {
        let mine = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { if mine == turn { work() } } }
    }
}

/// The window server's private menu bar calls, looked up at run time.
/// ponytail: main display only; a full-screen video on a second display would need that display's id.
@MainActor
private struct MenuBar {
    private let connection: Int32
    private let force: @convention(c) (Int32, UInt32, Bool) -> Int32
    private let alpha: @convention(c) (Int32, Double, Double, Float) -> Int32
    private let display: @convention(c) (Int32) -> Unmanaged<CFString>?
    private let space: @convention(c) (Int32, CFString) -> UInt64
    private let type: @convention(c) (Int32, UInt64) -> Int32
    private let shown: @convention(c) (Int32, UInt64) -> Bool

    init?() {
        guard let all = dlopen(nil, RTLD_NOW), let connect = dlsym(all, "SLSMainConnectionID"),
              let force = dlsym(all, "SLSSetMenuBarVisibilityOverrideOnDisplay"), let alpha = dlsym(all, "SLSSetMenuBarInsetAndAlpha"),
              let display = dlsym(all, "SLSCopyActiveMenuBarDisplayIdentifier"), let space = dlsym(all, "SLSManagedDisplayGetCurrentSpace"),
              let type = dlsym(all, "SLSSpaceGetType"), let shown = dlsym(all, "SLSIsMenuBarVisibleOnSpace") else { return nil }
        connection = unsafeBitCast(connect, to: (@convention(c) () -> Int32).self)()
        self.force = unsafeBitCast(force, to: (@convention(c) (Int32, UInt32, Bool) -> Int32).self)
        self.alpha = unsafeBitCast(alpha, to: (@convention(c) (Int32, Double, Double, Float) -> Int32).self)
        self.display = unsafeBitCast(display, to: (@convention(c) (Int32) -> Unmanaged<CFString>?).self)
        self.space = unsafeBitCast(space, to: (@convention(c) (Int32, CFString) -> UInt64).self)
        self.type = unsafeBitCast(type, to: (@convention(c) (Int32, UInt64) -> Int32).self)
        self.shown = unsafeBitCast(shown, to: (@convention(c) (Int32, UInt64) -> Bool).self)
    }

    private var current: UInt64 { display(connection).map { space(connection, $0.takeRetainedValue()) } ?? 0 }
    var isFullScreen: Bool { type(connection, current) == 4 }
    var isShown: Bool { shown(connection, current) }

    func hold() { _ = alpha(connection, 0, 1, 0); _ = force(connection, CGMainDisplayID(), true) }
    func letGo() { _ = force(connection, CGMainDisplayID(), false) }
    func release() { letGo(); _ = alpha(connection, 0, 1, 1) }
}
