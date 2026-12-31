import AppKit
import FridayCore

/// Something on screen, reached through macOS Accessibility. These calls work from any thread.
struct AXItem: @unchecked Sendable, Equatable {
    let element: AXUIElement

    static func == (a: AXItem, b: AXItem) -> Bool { CFEqual(a.element, b.element) }

    static func app(_ pid: pid_t) -> AXItem { AXItem(element: AXUIElementCreateApplication(pid)) }

    /// An app that has frozen shouldn't freeze Friday too.
    static func limitWaiting() { _ = AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1) }

    static func at(_ point: CGPoint) -> AXItem? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success, let found
        else { return nil }
        return AXItem(element: found)
    }

    var pid: pid_t {
        var pid: pid_t = 0
        _ = AXUIElementGetPid(element, &pid)
        return pid
    }

    // MARK: - Reading

    func value(_ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Several at once, which is much faster than one at a time.
    func values(_ names: [String]) -> [String: AnyObject]? {
        var output: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &output) == .success,
            let list = output as? [AnyObject], list.count == names.count
        else { return nil }
        var result: [String: AnyObject] = [:]
        for (name, value) in zip(names, list) where !(value is NSNull) && !Self.isError(value) { result[name] = value }
        return result
    }

    private static func isError(_ value: AnyObject) -> Bool {
        CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
    }

    static func text(_ value: AnyObject?) -> String? {
        if let text = value as? String { return text }
        if let text = value as? NSAttributedString { return text.string }
        return (value as? NSNumber)?.stringValue
    }

    func item(_ name: String) -> AXItem? { Self.item(value(name)) }
    static func item(_ value: AnyObject?) -> AXItem? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXItem(element: value as! AXUIElement)
    }

    func items(_ name: String, limit: Int = 400) -> [AXItem] {
        var output: CFArray?
        guard AXUIElementCopyAttributeValues(element, name as CFString, 0, limit, &output) == .success, let list = output as? [AnyObject] else { return [] }
        return list.compactMap { Self.item($0) }
    }

    static func rect(_ position: AnyObject?, _ size: AnyObject?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var corner = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &corner), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: corner, size: extent)
    }
    var frame: CGRect? { Self.rect(value("AXPosition"), value("AXSize")) }

    var actions: [String] {
        var names: CFArray?
        return AXUIElementCopyActionNames(element, &names) == .success ? names as? [String] ?? [] : []
    }

    // MARK: - Acting

    @discardableResult
    func turn(_ name: String, on: Bool) -> Bool {
        AXUIElementSetAttributeValue(element, name as CFString, NSNumber(value: on)) == .success
    }

    @discardableResult
    func perform(_ action: String) -> Bool {
        let result = AXUIElementPerformAction(element, action as CFString)
        // Apps often don't answer in time while they open a menu or a dialog, though the press worked.
        return result == .success || result == .cannotComplete
    }

    // MARK: - Describing

    private static let nodeNames = [
        "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp", "AXValue", "AXPosition", "AXSize", "AXEnabled", "AXFocused", "AXSelected",
    ]

    /// Nil if it's gone.
    func node() -> MacNode? {
        guard let values = values(Self.nodeNames), let role = values["AXRole"] as? String else { return nil }
        var names = ["AXTitle", "AXDescription", "AXPlaceholderValue"].compactMap { Self.text(values[$0]) }.filter { !$0.isEmpty }
        let isInput = ["AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXSlider", "AXCheckBox"].contains(role)
        if names.isEmpty, isInput, let title = item("AXTitleUIElement") {
            names = [Self.text(title.value("AXValue")) ?? Self.text(title.value("AXTitle")) ?? ""]
        }
        if names.isEmpty, ["AXButton", "AXMenuButton", "AXImage"].contains(role) { names = [Self.text(values["AXHelp"]) ?? ""] }
        let label = names.first ?? ""

        var node = MacNode(role: role, label: label, value: Self.text(values["AXValue"]), frame: Self.rect(values["AXPosition"], values["AXSize"]))
        node.subrole = values["AXSubrole"] as? String ?? ""
        // Any of its names can be what says it's a password.
        if MacTarget(appName: "", bundleID: nil, role: role, labels: names).isSecret { node.subrole = "AXSecureTextField" }
        node.isEnabled = values["AXEnabled"] as? Bool ?? true
        node.isFocused = values["AXFocused"] as? Bool ?? false
        node.isSelected = values["AXSelected"] as? Bool ?? false
        if ["AXGroup", "AXImage", "AXStaticText"].contains(role), !label.isEmpty { node.isPressable = actions.contains("AXPress") }
        return node
    }

    /// Only the visible rows of long lists.
    func children(role: String) -> [AXItem] {
        if ["AXTable", "AXOutline"].contains(role) {
            let rows = items("AXVisibleRows")
            if !rows.isEmpty { return rows }
        }
        if role == "AXList" {
            let visible = items("AXVisibleChildren")
            if !visible.isEmpty { return visible }
        }
        return items("AXChildren")
    }

    /// The words inside, such as a button's text or what a dialog says.
    func innerText(limit: Int, depth: Int) -> String {
        var found: [String] = [], queue = [(self, 0)], seen = 0
        while !queue.isEmpty, seen < limit {
            let (parent, level) = queue.removeFirst()
            for child in parent.items("AXChildren", limit: 30) {
                seen += 1
                guard seen <= limit else { break }
                guard let values = child.values(["AXRole", "AXTitle", "AXDescription", "AXValue"]) else { continue }
                let role = values["AXRole"] as? String ?? ""
                if ["AXStaticText", "AXHeading", "AXImage"].contains(role) {
                    let texts = ["AXValue", "AXTitle", "AXDescription"].compactMap { Self.text(values[$0]) }
                    if let text = texts.first(where: { !$0.isEmpty }) { found.append(text) }
                }
                if level < depth, role != "AXStaticText" { queue.append((child, level + 1)) }
            }
        }
        return found.joined(separator: " ")
    }
}
