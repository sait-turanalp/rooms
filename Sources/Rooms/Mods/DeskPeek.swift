import Foundation

/// Resting on the desk row shows the real desk behind the palette. Closing the palette without
/// choosing brings the room back. The short wait keeps the windows still while you pass over the row.
@MainActor
final class DeskPeek {
    private(set) var isShowing = false
    private var wait: Task<Void, Never>?

    func start(_ show: @escaping @MainActor () -> Void) {
        guard !isShowing, wait == nil else { return }
        wait = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            wait = nil
            isShowing = true
            show()
        }
    }

    /// The selection moved on before the desk was shown.
    func cancelWait() {
        wait?.cancel()
        wait = nil
    }

    /// Ends the peek; true if the desk was showing, so the caller knows whether to put the room back.
    @discardableResult
    func end() -> Bool {
        cancelWait()
        defer { isShowing = false }
        return isShowing
    }
}
