import AppKit

/// Watches for holding Right Option and pressing Escape, in any app.
/// macOS only allows this once Friday is turned on under Accessibility.
@MainActor
final class Hotkeys {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key was pressed too, so this is a shortcut or an accent, not talking.
    var onCancel: () -> Void = {}
    var onEscape: () -> Void = {}

    private var monitors: [Any] = []
    private var isHeld = false
    private static let rightOption: UInt = 0x40  // NX_DEVICERALTKEYMASK

    static func isAllowed(askUser: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": askUser] as CFDictionary)
    }

    func start() {
        guard monitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(monitor)
        }
    }

    private func handle(_ event: NSEvent) {
        // Keys Friday presses for Claude aren't the user's.
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MacInput.marker { return }
        if event.type == .keyDown {
            if isHeld {
                isHeld = false
                onCancel()
            } else if event.keyCode == 53 {
                onEscape()
            }
            return
        }
        let down = event.modifierFlags.rawValue & Self.rightOption != 0
        let others = !event.modifierFlags.intersection([.command, .control, .shift]).isEmpty
        if down, !isHeld, event.keyCode == 61, !others {
            isHeld = true
            onPress()
        } else if isHeld, others {
            isHeld = false
            onCancel()
        } else if !down, isHeld {
            isHeld = false
            onRelease()
        }
    }
}
