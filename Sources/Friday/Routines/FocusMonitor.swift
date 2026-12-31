import AppKit
import FridayCore

/// Tells focus mode as soon as another app comes forward. Focus mode itself decides whether to say
/// anything, and `Routines.run` checks Chrome's front tab every few seconds while it's on.
@MainActor
final class FocusMonitor: NSObject {
    private let focus: FocusMode

    init(_ focus: FocusMode) {
        self.focus = focus
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appCameForward), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @objc private func appCameForward() {
        let focus = focus
        Task { await focus.look() }
    }
}
