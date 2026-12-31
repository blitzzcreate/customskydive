import AppKit
import FridayCore

/// Makes clicks and key presses.
enum MacInput {
    /// Marks Friday's own events, so its Escape and Right Option shortcuts can ignore them.
    static let marker: Int64 = 0x4652_4944

    /// Separate from the real keyboard, so a key the user is holding doesn't turn typing into shortcuts.
    private static func source() -> CGEventSource? { CGEventSource(stateID: .privateState) }

    private static func mouse(_ type: CGEventType, _ point: CGPoint, _ button: CGMouseButton = .left, clicks: Int64 = 1) {
        guard let event = CGEvent(mouseEventSource: source(), mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: clicks)
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.flags = []
        event.post(tap: .cghidEventTap)
    }

    static func click(_ point: CGPoint, _ kind: MacRisk.Click) {
        mouse(.mouseMoved, point)
        let isRight = kind == .right
        for count in 1...(kind == .double ? 2 : 1) {
            mouse(isRight ? .rightMouseDown : .leftMouseDown, point, isRight ? .right : .left, clicks: Int64(count))
            mouse(isRight ? .rightMouseUp : .leftMouseUp, point, isRight ? .right : .left, clicks: Int64(count))
        }
    }

    static func drag(from start: CGPoint, to end: CGPoint) async {
        mouse(.mouseMoved, start)
        mouse(.leftMouseDown, start)
        try? await Task.sleep(for: .milliseconds(150))
        for step in 1...20 {
            if Task.isCancelled { break }
            let part = Double(step) / 20
            mouse(.leftMouseDragged, CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            try? await Task.sleep(for: .milliseconds(15))
        }
        // If the user stopped it, put it back where it started. The button must always come up again.
        let last = Task.isCancelled ? start : end
        mouse(.leftMouseDragged, last)
        mouse(.leftMouseUp, last)
    }

    static func scroll(at point: CGPoint, down: Int32, right: Int32) {
        mouse(.mouseMoved, point)
        guard let event = CGEvent(scrollWheelEvent2Source: source(), units: .line, wheelCount: 2, wheel1: -down, wheel2: -right, wheel3: 0) else { return }
        event.location = point
        event.setIntegerValueField(.eventSourceUserData, value: marker)
        event.post(tap: .cghidEventTap)
    }

    /// Keys go straight to one app, so they can't land in Friday's own windows or whatever just came to the front.
    static func press(_ keys: MacKeys, in pid: pid_t) {
        var flags: CGEventFlags = []
        if keys.modifiers.contains(.command) { flags.insert(.maskCommand) }
        if keys.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if keys.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if keys.modifiers.contains(.control) { flags.insert(.maskControl) }
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source(), virtualKey: keys.code, keyDown: isDown) else { return }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.postToPid(pid)
        }
    }

    /// Types characters whatever the keyboard layout.
    static func enter(_ text: String, in pid: pid_t) {
        let characters = Array(text.utf16)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source(), virtualKey: 0, keyDown: isDown) else { return }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            event.postToPid(pid)
        }
    }
}
