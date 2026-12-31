import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One thing on screen, as Accessibility describes it.
public struct MacNode: Equatable, Sendable {
    public var role: String
    public var subrole = ""
    public var label: String
    public var value: String?
    public var frame: CGRect?
    public var isEnabled = true
    public var isFocused = false
    public var isSelected = false
    /// For something without a usual role that can still be pressed.
    public var isPressable = false

    public init(role: String, label: String = "", value: String? = nil, frame: CGRect? = nil) {
        self.role = role
        self.label = label
        self.value = value
        self.frame = frame
    }

    public var isSecret: Bool { MacTarget.isSecret(role: role, subrole: subrole, labels: [label]) }
}

/// Turns what's on screen into a short text outline, within strict limits on time and size.
public struct MacOutline<Element> {
    public struct Limits: Sendable {
        public var seconds = 2.5
        public var visits = 4_000
        public var lines = 300
        public var depth = 70
        public var characters = 14_000
        public var valueLength = 600
        public init() {}
    }

    public private(set) var text = ""
    /// What each id points to. Text can't be acted on, so it has no id.
    public private(set) var elements: [(id: Int, element: Element, node: MacNode)] = []
    public private(set) var visits = 0
    public private(set) var isCut = false

    private var lines = 0

    /// - Parameters:
    ///   - firstID: Ids keep counting up between readings, so an old one never points at something new.
    ///   - area: Skips what's scrolled out of this area. Nil shows everything.
    ///   - find: Only lists things containing this text.
    public init(
        roots: [Element], firstID: Int, area: CGRect? = nil, find: String? = nil, limits: Limits = Limits(),
        clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        describe: (Element) -> MacNode?, children: (Element, MacNode) -> [Element]
    ) throws {
        let end = clock() + limits.seconds
        let wanted = find.map { MacText.words($0).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        var nextID = firstID
        // An explicit stack, because web pages can nest very deeply.
        var stack = roots.reversed().map { (element: $0, depth: 0, indent: 0, parentLabel: "", area: area) }

        /// Text inside a button that has no title of its own.
        func innerText(_ element: Element, _ node: MacNode) -> String {
            var found: [String] = [], queue = [(element, node, 0)], seen = 0
            while !queue.isEmpty, seen < 20, found.count < 5, clock() < end {
                let (parent, parentNode, level) = queue.removeFirst()
                for child in children(parent, parentNode).prefix(8) {
                    seen += 1
                    visits += 1
                    guard let inner = describe(child) else { continue }
                    let text = inner.label.isEmpty && inner.role == "AXStaticText" ? inner.value ?? "" : inner.label
                    if !text.isEmpty { found.append(text) } else if level < 3 { queue.append((child, inner, level + 1)) }
                }
            }
            return found.joined(separator: " ")
        }

        while let item = stack.popLast() {
            try Task.checkCancellation()
            guard visits < limits.visits, lines < limits.lines, text.count < limits.characters, clock() < end else {
                isCut = true
                break
            }
            visits += 1
            guard var node = describe(item.element) else { continue }
            let hasSize = node.frame.map { $0.width > 1 && $0.height > 1 } ?? true
            // Dialogs, menus and pop-overs can stick out of their window. Scrolling areas hide what's outside them.
            var area = item.area
            if hasSize, let frame = node.frame {
                if ["AXSheet", "AXMenu", "AXPopover"].contains(node.role) { area = frame }
                if let visible = area, !frame.intersects(visible) { continue }
                if node.role == "AXScrollArea" { area = area?.intersection(frame) }
            }

            let isLeaf = Self.leaves.contains(node.role)
            if isLeaf, node.label.isEmpty { node.label = innerText(item.element, node) }
            let isText = ["AXStaticText", "AXHeading"].contains(node.role)
            if isText, node.label.isEmpty { node.label = node.value ?? "" }

            let line = hasSize || node.role == "AXMenuItem" ? Self.line(node, valueLength: limits.valueLength) : nil
            var indent = item.indent
            let isRepeat = isText && !node.isPressable && item.parentLabel.contains(MacText.short(node.label, limit: limits.valueLength))
            if let line, !isRepeat {
                let matches = wanted.map { MacText.words(line).joined(separator: " ").contains($0) } ?? true
                if matches {
                    let canAct = !isText || node.isPressable
                    text += String(repeating: " ", count: wanted == nil ? min(indent, 12) : 0) + (canAct ? "e\(nextID) " : "") + line + "\n"
                    lines += 1
                    if canAct {
                        elements.append((nextID, item.element, node))
                        nextID += 1
                    }
                    indent += 1
                }
            }
            guard !isLeaf || node.label.isEmpty, item.depth < limits.depth else { continue }
            let parentLabel = line == nil ? item.parentLabel : MacText.short(node.label, limit: limits.valueLength)
            for child in children(item.element, node).reversed() { stack.append((child, item.depth + 1, indent, parentLabel, area)) }
        }
    }

    private static var leaves: Set<String> {
        ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSwitch", "AXStaticText", "AXTextField", "AXTextArea", "AXImage", "AXSlider"]
    }

    private static var names: [String: String] {
        [
            "AXTextArea": "text box", "AXTextField": "text field", "AXStaticText": "", "AXPopUpButton": "pop-up", "AXMenuButton": "menu button", "AXCheckBox": "checkbox",
            "AXRadioButton": "radio button", "AXComboBox": "combo box", "AXWebArea": "web page", "AXMenuItem": "menu item", "AXTabGroup": "tabs", "AXOutline": "list", "AXTable": "table",
            "AXDisclosureTriangle": "disclosure", "AXMenuBarItem": "menu", "AXSheet": "dialog", "AXValueIndicator": "", "AXGroup": "group", "AXCell": "cell", "AXRow": "row",
        ]
    }

    /// Nil when there's nothing worth saying, like an unnamed group.
    private static func line(_ node: MacNode, valueLength: Int) -> String? {
        let label = MacText.short(node.label, limit: 300)
        let isInput = ["AXTextField", "AXTextArea", "AXComboBox", "AXSlider", "AXCheckBox", "AXRadioButton", "AXSwitch", "AXPopUpButton", "AXDisclosureTriangle", "AXIncrementor"].contains(node.role)
        let alwaysShown = isInput || ["AXButton", "AXMenuButton", "AXWindow", "AXSheet", "AXWebArea", "AXLink"].contains(node.role)
        if ["AXStaticText", "AXHeading"].contains(node.role) {
            guard !label.isEmpty else { return nil }
            let text = MacText.short(node.label, limit: valueLength)
            return (node.role == "AXHeading" ? "heading " : "") + "\"\(text)\"" + (node.isPressable ? " (pressable)" : "")
        }
        // Unnamed rows and containers only add clutter. Their contents still show.
        guard alwaysShown || !label.isEmpty || node.isSelected && node.role == "AXRow" else { return nil }

        var parts = [names[node.role] ?? MacText.words(String(node.role.dropFirst(2))).joined(separator: " ")]
        if !label.isEmpty { parts.append("\"\(label)\"") }
        if node.isSecret {
            parts.append(node.value.map { $0.isEmpty } == true ? "= (empty)" : "= (hidden)")
        } else if isInput, let value = node.value {
            let isToggle = ["AXCheckBox", "AXRadioButton", "AXSwitch", "AXDisclosureTriangle"].contains(node.role)
            if isToggle {
                parts.append(["0": "(off)", "1": "(on)"][value] ?? "(mixed)")
            } else if !value.isEmpty {
                let short = MacText.short(value, limit: valueLength)
                parts.append("= \"\(short)\"" + (value.count > valueLength ? " (\(value.count) characters)" : ""))
            }
        }
        if !node.isEnabled { parts.append("(disabled)") }
        if node.isSelected { parts.append("(selected)") }
        if node.isFocused { parts.append("(focused)") }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
