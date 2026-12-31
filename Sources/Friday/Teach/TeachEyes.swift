import ApplicationServices
import Foundation
import FridayCore

/// Takes quick looks at the app in front, so a lesson can tell when something changed.
/// Asking another app a question can stall, so this stays off the main thread.
enum TeachEyes {
    private static let queue = DispatchQueue(label: "friday.teach.eyes")

    /// `points` are the middles of the marks. What's read is only compared, never kept or sent.
    static func glance(at points: [Int: CGPoint], app: pid_t) async -> TeachProgress.Glance {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read(points, app)) }
        }
    }

    private static func read(_ points: [Int: CGPoint], _ pid: pid_t) -> TeachProgress.Glance {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var glance = TeachProgress.Glance()
        var window: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, "AXFocusedWindow" as CFString, &window)
        // The app is busy, so asking more would only wait longer.
        if result == .cannotComplete { return glance }
        var title = ""
        if result == .success, let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
            title = text("AXTitle", of: window as! AXUIElement) ?? ""
        }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &windows)
        glance.window = "\(pid)|\((windows as? [AnyObject])?.count ?? 0)|\(title)"

        for (index, point) in points {
            var found: AXUIElement?
            // Asking the app itself, not the whole system, looks past Friday's own overlay.
            let result = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found)
            if result == .cannotComplete { return glance }
            guard let found else { continue }
            AXUIElementSetMessagingTimeout(found, 0.3)
            let role = text("AXRole", of: found) ?? ""
            // A whole document is a lot to read again and again. Its length will do.
            let value = role == "AXTextArea" ? "AXNumberOfCharacters" : "AXValue"
            let details = ["AXTitle", "AXDescription", "AXEnabled", "AXSelected", "AXExpanded", value]
            glance.marks[index] = details.reduce(role) { $0 + "|" + (text($1, of: found) ?? "") }
        }
        return glance
    }

    private static func text(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        if let text = value as? String { return text }
        return (value as? NSNumber)?.stringValue
    }
}
