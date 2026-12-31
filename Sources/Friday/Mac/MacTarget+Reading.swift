import AppKit
import FridayCore

extension MacTarget {
    /// An app, with nothing in particular identified in it.
    init(pid: pid_t) {
        let app = NSRunningApplication(processIdentifier: pid)
        self.init(appName: app?.localizedName ?? "an unknown app", bundleID: app?.bundleIdentifier)
        isFriday = pid == getpid()
    }

    private static let pressable: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSwitch", "AXTab", "AXDockItem", "AXDisclosureTriangle",
    ]
    private static let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog", "AXApplicationAlert"]

    private static func names(_ values: [String: AnyObject]) -> [String] {
        ["AXTitle", "AXDescription", "AXPlaceholderValue"].compactMap { AXItem.text(values[$0]) }
    }

    /// Everything the rules need to know about an element, read fresh. Nil if it's gone.
    /// - Returns: The target, and the process of the app whose window it's in.
    static func read(_ item: AXItem) -> (target: MacTarget, pid: pid_t)? {
        let wanted = ["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXPlaceholderValue", "AXHelp", "AXValue", "AXWindow", "AXTopLevelUIElement", "AXURL"]
        guard let values = item.values(wanted), let role = values["AXRole"] as? String else { return nil }

        // Web pages and settings panes run in helper processes, so the window says which app this really is.
        let window = AXItem.item(values["AXWindow"]) ?? AXItem.item(values["AXTopLevelUIElement"])
        let pid = window?.pid ?? item.pid
        var target = MacTarget(pid: pid)
        if item.pid != pid {
            let helper = MacTarget(pid: item.pid)
            if MacRisk.unsafeReason(for: helper) != nil { target = helper }
        }
        target.role = role
        target.subrole = values["AXSubrole"] as? String ?? ""
        target.value = AXItem.text(values["AXValue"]).map { String($0.prefix(4_000)) }
        target.windowTitle = window.flatMap { AXItem.text($0.value("AXTitle")) }

        var found = names(values)
        if role == "AXStaticText" { found.append(target.value ?? "") }
        if target.isText, found.allSatisfy({ $0.isEmpty }), let title = item.item("AXTitleUIElement") {
            found.append(AXItem.text(title.value("AXValue")) ?? AXItem.text(title.value("AXTitle")) ?? "")
        }

        // Looks outward for the button this belongs to, the web page, and any dialog.
        var control = pressable.contains(role) ? item : nil
        var dialog: AXItem?, parent: AXItem? = item, level = 0
        while let current = parent, level < 80 {
            let info = level == 0 ? values : current.values(["AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXURL"]) ?? [:]
            let kind = info["AXRole"] as? String ?? "", subkind = info["AXSubrole"] as? String ?? ""
            if control == nil, !target.isText, level <= 6, pressable.contains(kind) {
                control = current
                target.role = kind
                target.subrole = subkind
                found = names(info) + found
            }
            if kind == "AXWebArea" {
                target.isWeb = true
                let address = (info["AXURL"] as? URL)?.absoluteString ?? AXItem.text(info["AXURL"])
                // Frames inside a page can be blank. Then the page around them counts.
                let hasHost = target.pageURL.flatMap { URL(string: $0)?.host } != nil
                if !hasHost, let address { target.pageURL = address }
                target.pageTitle = [AXItem.text(info["AXTitle"]), AXItem.text(info["AXDescription"]), target.pageTitle].compactMap { $0 }.first { !$0.isEmpty }
            }
            if dialog == nil, kind == "AXSheet" || dialogs.contains(subkind) { dialog = current }
            if kind == "AXWindow" || kind == "AXApplication" { break }
            parent = current.item("AXParent")
            level += 1
        }
        if let control, ["AXButton", "AXLink", "AXMenuButton", "AXPopUpButton", "AXSwitch"].contains(target.role) {
            found.append(control.innerText(limit: 20, depth: 3))
        }
        if found.allSatisfy({ $0.isEmpty }) { found.append(AXItem.text(values["AXHelp"]) ?? "") }
        target.labels = found.filter { !$0.isEmpty }.map { String($0.prefix(500)) }

        if let dialog {
            let parts = [AXItem.text(dialog.value("AXTitle")) ?? "", dialog.innerText(limit: 80, depth: 5)]
            target.dialogText = parts.filter { !$0.isEmpty }.joined(separator: ". ")
        }
        if let button = dialog?.item("AXDefaultButton") ?? window?.item("AXDefaultButton") {
            let texts = [AXItem.text(button.value("AXTitle")), AXItem.text(button.value("AXDescription"))]
            target.defaultButton = texts.compactMap { $0 }.first { !$0.isEmpty } ?? ""
        }
        if role == "AXGroup" || role == "AXWebArea" { target.isEditable = isEditable(item) }
        if !target.isText { target.draft = draft(pid, window: window, besides: item) }
        return (target, pid)
    }

    /// Some web editors, and Mail's message window, are editable without being text boxes.
    private static func isEditable(_ item: AXItem) -> Bool {
        var can: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(item.element, "AXValue" as CFString, &can) == .success && can.boolValue
    }

    /// What the user or Friday has typed in the same window, so a question about Send can say what's being sent.
    private static func draft(_ pid: pid_t, window: AXItem?, besides item: AXItem) -> String? {
        guard let focused = AXItem.app(pid).item("AXFocusedUIElement"), focused != item, focused.item("AXWindow") == window, let node = focused.node(),
            !node.isSecret, ["AXTextField", "AXTextArea", "AXComboBox"].contains(node.role)
        else { return nil }
        return node.value.map { String($0.prefix(2_000)) }
    }
}
