import AppKit
import FridayCore

/// Finds commands in an app's menu bar without opening it.
enum MacMenus {
    /// A menu title holds one menu, which holds the commands.
    private static func entries(_ parent: AXItem) -> [AXItem] {
        var found: [AXItem] = []
        for child in parent.items("AXChildren") {
            if AXItem.text(child.value("AXRole")) == "AXMenu" { found += child.items("AXChildren") } else { found.append(child) }
        }
        return found
    }

    private static func title(_ item: AXItem) -> String { AXItem.text(item.value("AXTitle")) ?? "" }

    /// What the app says a shortcut does, such as "Delete Message".
    static func command(for keys: MacKeys, in pid: pid_t) -> String? {
        guard let bar = AXItem.app(pid).item("AXMenuBar") else { return nil }
        let end = ProcessInfo.processInfo.systemUptime + 0.8
        // Skips the Apple menu.
        var queue = Array(entries(bar).dropFirst())
        while !queue.isEmpty, ProcessInfo.processInfo.systemUptime < end {
            for item in entries(queue.removeFirst()) {
                guard let values = item.values(["AXTitle", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemCmdVirtualKey"]) else { continue }
                let character = values["AXMenuItemCmdChar"] as? String
                let code = (values["AXMenuItemCmdVirtualKey"] as? NSNumber)?.intValue
                let modifiers = (values["AXMenuItemCmdModifiers"] as? NSNumber)?.intValue ?? 0
                if keys.matchesMenu(character: character, modifiers: modifiers, virtualKey: code) { return AXItem.text(values["AXTitle"]) }
                queue.append(item)
            }
        }
        return nil
    }

    /// Follows names like ["File", "Export…"]. The error lists what's there, so Claude can pick from it.
    static func find(_ path: [String], in pid: pid_t) throws -> AXItem {
        guard var current = AXItem.app(pid).item("AXMenuBar") else { throw MacError("That app has no menus.") }
        for name in path {
            let options = entries(current)
            guard let match = options.first(where: { plain(title($0)) == plain(name) }) else {
                throw MacError("There's no \"\(name)\" there. Choose one of: \(list(options))")
            }
            current = match
        }
        let inside = entries(current)
        guard inside.isEmpty, !path.isEmpty else { throw MacError("Choose one of: \(list(inside))") }
        return current
    }

    private static func list(_ items: [AXItem]) -> String { items.map(title).filter { !$0.isEmpty }.prefix(60).joined(separator: ", ") }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces).lowercased()
    }
}
