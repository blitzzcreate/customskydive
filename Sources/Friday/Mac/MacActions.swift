import AppKit
import FridayCore

/// The tools that click, type and scroll. Each one judges its target, asks if needed, then judges it again right before acting.
struct MacActions: Sendable {
    let screen: MacScreen
    private let turn = MacTurn()

    init(screen: MacScreen) { self.screen = screen }

    func tools() -> [Tool] { [press(), chooseMenu(), typeText(), pressKeys(), scroll(), drag()] }

    private static let element: JSON = ["type": "string", "description": "An id from read_screen, such as e12."]
    private static let pictureSpot: [String: JSON] = [
        "element": element,
        "picture": ["type": "string", "description": "An id from look_at_screen, such as p3. Use with x and y, only when there's no element id."],
        "x": ["type": "number"], "y": ["type": "number"],
    ]

    private static func prepare() throws {
        try MacPermissions.require(.accessibility)
        AXItem.limitWaiting()
    }

    /// Where typing would go in an app right now.
    private static func focus(_ pid: pid_t) -> (item: AXItem?, target: MacTarget) {
        if let item = AXItem.app(pid).item("AXFocusedUIElement"), let found = MacTarget.read(item) { return (item, found.target) }
        var target = MacTarget(pid: pid)
        target.windowTitle = MacScreen.window(of: pid).flatMap { AXItem.text($0.value("AXTitle")) }
        return (nil, target)
    }

    // MARK: - Clicking

    private struct Press: Sendable {
        let spot: MacScreen.Spot
        let kind: MacRisk.Click
    }

    private func press() -> Tool {
        let screen = screen, turn = turn
        return MacTool.checked(
            "press",
            "Clicks something: a button, link, field, menu item or window. Give an element id, or a spot in a picture. Read the screen afterwards if you need to know what happened.",
            properties: Self.pictureSpot.merging(
                ["kind": ["type": "string", "enum": ["click", "double", "right"], "description": "Defaults to click."]]) { $1 },
            check: { input -> (Risk, Press) in
                try Self.prepare()
                guard let spot = try await screen.spot(input) else { throw MacError("Give an element id, or a picture with x and y.") }
                let kind = MacRisk.Click(rawValue: input["kind"].string ?? "click") ?? .click
                return (MacRisk.click(try MacScreen.target(spot).target, kind), Press(spot: spot, kind: kind))
            },
            run: { plan, approved in
                try await turn.run {
                    try await Self.click(plan, approved)
                    return ToolResult.text("Done.")
                }
            })
    }

    private static func click(_ plan: Press, _ approved: Risk) async throws {
        let (target, pid) = try MacScreen.target(plan.spot)
        try MacTool.requireSame(approved, MacRisk.click(target, plan.kind))
        switch plan.spot {
        case .item(let item):
            if target.role == "AXWindow" {
                if item.value("AXMinimized") as? Bool == true { item.turn("AXMinimized", on: false) }
                return try await MacScreen.bringForward(pid, window: item)
            }
            if plan.kind == .click, !target.isText, item.actions.contains("AXPress"), item.perform("AXPress") { break }
            try await MacScreen.bringForward(pid, window: item.item("AXWindow"))
            let point = try MacScreen.clickPoint(for: item)
            // Bringing the app forward takes a moment, so check once more.
            try MacTool.requireSame(approved, MacRisk.click(try MacScreen.target(plan.spot).target, plan.kind))
            MacInput.click(point, plan.kind)
        case .point(let point):
            MacInput.click(point, plan.kind)
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    // MARK: - Menus

    private struct MenuChoice: Sendable {
        let item: AXItem
        let pid: pid_t
    }

    private func chooseMenu() -> Tool {
        let turn = turn
        return MacTool.checked(
            "choose_menu",
            "Picks a command from an app's menu bar, such as [\"File\", \"Export\"]. Stop early, or pass an empty list, to get the choices back.",
            properties: ["path": ["type": "array", "items": ["type": "string"]], "app": MacTools.app], required: ["path"],
            check: { input -> (Risk, MenuChoice) in
                try Self.prepare()
                let pid = try await MacScreen.app(named: input["app"].string)
                let choice = MenuChoice(item: try MacMenus.find((input["path"].array ?? []).compactMap(\.string), in: pid), pid: pid)
                return (try Self.judge(choice), choice)
            },
            run: { choice, approved in
                try await turn.run {
                    try await MacScreen.bringForward(choice.pid)
                    try MacTool.requireSame(approved, Self.judge(choice))
                    guard choice.item.value("AXEnabled") as? Bool ?? true else { throw MacError("That command is dimmed right now.") }
                    guard choice.item.perform("AXPress") else { throw MacError("That menu command didn't respond.") }
                    return ToolResult.text("Done.")
                }
            })
    }

    private static func judge(_ choice: MenuChoice) throws -> Risk {
        guard let node = choice.item.node() else { throw MacError.stale }
        // The window behind matters too, such as a privacy page in System Settings.
        var target = focus(choice.pid).target
        target.role = "AXMenuItem"
        target.subrole = ""
        target.labels = [node.label]
        target.isWeb = false
        target.isEditable = false
        target.dialogText = nil
        return MacRisk.click(target)
    }

    // MARK: - Typing

    private struct Typing: Sendable {
        let pid: pid_t
        /// Nil to use whatever has focus.
        let item: AXItem?
        let text: String
        let isReplacing: Bool
    }

    private func typeText() -> Tool {
        let screen = screen, turn = turn
        return MacTool.checked(
            "type_text", "Types text into a field, or wherever the cursor is. A new line in the text presses Return, which sends the message in chat apps.",
            properties: [
                "text": ["type": "string"], "element": Self.element, "app": MacTools.app,
                "replace": ["type": "boolean", "description": "Replaces what's in the field instead of adding to it."],
            ], required: ["text"],
            check: { input -> (Risk, Typing) in
                try Self.prepare()
                let text = (input["text"].string ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                // A tab would move to another field, or a button.
                guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" }) else {
                    throw MacError("Text can't include tabs or control characters. Use press_keys for the Tab key.")
                }
                guard text.count <= 20_000 else { throw MacError("That's too much to type at once. Do at most 20,000 characters.") }
                let isReplacing = input["replace"].bool ?? false
                if case .item(let item)? = try await screen.spot(["element": input["element"]]) {
                    let found = try MacScreen.target(.item(item))
                    return (
                        MacRisk.type(text, into: found.target, replacing: isReplacing),
                        Typing(pid: found.pid, item: item, text: text, isReplacing: isReplacing)
                    )
                }
                let pid = try await MacScreen.app(named: input["app"].string)
                let current = Self.focus(pid)
                return (
                    MacRisk.type(text, into: current.target, replacing: isReplacing), Typing(pid: pid, item: current.item, text: text, isReplacing: isReplacing)
                )
            },
            run: { plan, approved in try await turn.run { try await Self.enter(plan, approved) } })
    }

    private static func enter(_ plan: Typing, _ approved: Risk) async throws -> ToolResult {
        try await MacScreen.bringForward(plan.pid, window: plan.item?.item("AXWindow"))
        if let item = plan.item, AXItem.app(plan.pid).item("AXFocusedUIElement") != item {
            item.turn("AXFocused", on: true)
            try await Task.sleep(for: .milliseconds(120))
        }
        let focused = AXItem.app(plan.pid).item("AXFocusedUIElement")
        if let item = plan.item {
            guard let focused, focused == item || MacScreen.contains(item, focused) else {
                throw MacError("I couldn't put the cursor there. Press the field first, then type.")
            }
            try MacTool.requireSame(approved, MacRisk.type(plan.text, into: try MacScreen.target(.item(item)).target, replacing: plan.isReplacing))
            // The part that really gets the keys mustn't be riskier than what was approved.
            if focused != item {
                let inner = MacRisk.type(plan.text, into: try MacScreen.target(.item(focused)).target, replacing: plan.isReplacing)
                guard inner == .none || inner == approved else { throw MacError("Read the screen again and pick the field inside that one.") }
            }
        } else {
            try MacTool.requireSame(approved, MacRisk.type(plan.text, into: focus(plan.pid).target, replacing: plan.isReplacing))
        }

        var typed = 0
        func checkCursor() throws {
            try Task.checkCancellation()
            guard AXItem.app(plan.pid).item("AXFocusedUIElement") == focused else {
                throw MacError("The cursor moved after \(typed) characters, so I stopped typing. Read the screen again.")
            }
        }
        if plan.isReplacing {
            MacInput.press(MacKeys("cmd+a")!, in: plan.pid)
            try await Task.sleep(for: .milliseconds(50))
            if plan.text.isEmpty {
                try checkCursor()
                MacInput.press(MacKeys("delete")!, in: plan.pid)
            }
        }
        for (number, line) in plan.text.components(separatedBy: "\n").enumerated() {
            if number > 0 {
                try checkCursor()
                MacInput.press(MacKeys("return")!, in: plan.pid)
                typed += 1
                try await Task.sleep(for: .milliseconds(40))
            }
            // Longer pieces than this can get cut off.
            var piece = "", length = 0
            for (index, character) in line.enumerated() {
                piece.append(character)
                length += character.utf16.count
                guard length >= 12 || index == line.count - 1 else { continue }
                try checkCursor()
                MacInput.enter(piece, in: plan.pid)
                typed += piece.count
                (piece, length) = ("", 0)
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        return .text("Typed it.")
    }

    private struct Keys: Sendable {
        let pid: pid_t
        let keys: MacKeys
        let times: Int
        let menuItem: String?
    }

    private func pressKeys() -> Tool {
        let turn = turn
        return MacTool.checked(
            "press_keys", "Presses a key or shortcut in an app, such as \"cmd+s\", \"tab\", \"return\" or \"down\". It goes to whatever is selected there.",
            properties: [
                "keys": ["type": "string"], "times": ["type": "integer", "description": "Repeats it, up to 50. Defaults to 1."], "app": MacTools.app,
            ], required: ["keys"],
            check: { input -> (Risk, Keys) in
                try Self.prepare()
                guard let keys = MacKeys(input["keys"].string ?? "") else {
                    throw MacError("I don't know that key. Write it like cmd+shift+s, one shortcut at a time.")
                }
                let pid = try await MacScreen.app(named: input["app"].string)
                let isShortcut = !keys.modifiers.isDisjoint(with: [.command, .control]) || keys.key.count > 1 && keys.key.hasPrefix("f")
                let menuItem = isShortcut ? MacMenus.command(for: keys, in: pid) : nil
                let plan = Keys(pid: pid, keys: keys, times: min(max(input["times"].int ?? 1, 1), 50), menuItem: menuItem)
                return (MacRisk.press(keys, on: Self.focus(pid).target, menuItem: menuItem), plan)
            },
            run: { plan, approved in
                try await turn.run {
                    try await MacScreen.bringForward(plan.pid)
                    for count in 0..<plan.times {
                        try Task.checkCancellation()
                        // Each press can move the selection, so each one is judged.
                        guard MacRisk.press(plan.keys, on: Self.focus(plan.pid).target, menuItem: plan.menuItem) == approved else {
                            if count == 0 { throw MacError.changed }
                            throw MacError("Pressed it \(count) times, then stopped because something else was selected. Read the screen again.")
                        }
                        MacInput.press(plan.keys, in: plan.pid)
                        try await Task.sleep(for: .milliseconds(60))
                    }
                    return ToolResult.text("Done.")
                }
            })
    }

    // MARK: - Moving around

    private struct Scroll: Sendable {
        let point: CGPoint
        let down: Int32
        let right: Int32
    }

    private func scroll() -> Tool {
        let screen = screen, turn = turn
        return MacTool.checked(
            "scroll", "Scrolls the front window, or whatever is at an element or spot.",
            properties: Self.pictureSpot.merging([
                "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                "amount": ["type": "integer", "description": "Lines, up to 100. Defaults to 15, about half a window."], "app": MacTools.app,
            ]) { $1 }, required: ["direction"],
            check: { input -> (Risk, Scroll) in
                try Self.prepare()
                let point: CGPoint
                switch try await screen.spot(input) {
                case .point(let place)?: point = place
                case .item(let item)?:
                    guard let frame = item.frame else { throw MacError.stale }
                    point = CGPoint(x: frame.midX, y: frame.midY)
                case nil:
                    let pid = try await MacScreen.app(named: input["app"].string)
                    guard let window = MacScreen.window(of: pid), let frame = window.frame else { throw MacError("That app has no window to scroll.") }
                    try await MacScreen.bringForward(pid, window: window)
                    point = CGPoint(x: frame.midX, y: frame.midY)
                }
                let amount = Int32(min(max(input["amount"].int ?? 15, 1), 100))
                var plan = Scroll(point: point, down: amount, right: 0)
                switch input["direction"].string {
                case "up": plan = Scroll(point: point, down: -amount, right: 0)
                case "left": plan = Scroll(point: point, down: 0, right: -amount)
                case "right": plan = Scroll(point: point, down: 0, right: amount)
                default: break
                }
                return (MacRisk.scroll(try MacScreen.target(.point(point)).target), plan)
            },
            run: { plan, approved in
                try await turn.run {
                    try MacTool.requireSame(approved, MacRisk.scroll(try MacScreen.target(.point(plan.point)).target))
                    MacInput.scroll(at: plan.point, down: plan.down, right: plan.right)
                    try await Task.sleep(for: .milliseconds(250))
                    return ToolResult.text("Scrolled. Read the screen again to see what's there now.")
                }
            })
    }

    private struct Drag: Sendable {
        let start: CGPoint
        let end: CGPoint
    }

    private func drag() -> Tool {
        let screen = screen, turn = turn
        return MacTool.checked(
            "drag", "Drags from one spot to another in a picture, such as a slider or a drawing. To move files, use move_files.",
            properties: [
                "picture": ["type": "string"], "from_x": ["type": "number"], "from_y": ["type": "number"], "to_x": ["type": "number"], "to_y": ["type": "number"],
            ], required: ["picture", "from_x", "from_y", "to_x", "to_y"],
            check: { input -> (Risk, Drag) in
                try Self.prepare()
                guard case .point(let start)? = try await screen.spot(input, x: "from_x", y: "from_y"),
                    case .point(let end)? = try await screen.spot(input, x: "to_x", y: "to_y")
                else { throw MacError("Give a picture and two spots in it.") }
                let plan = Drag(start: start, end: end)
                return (try Self.judge(plan), plan)
            },
            run: { plan, approved in
                try await turn.run {
                    try MacTool.requireSame(approved, Self.judge(plan))
                    await MacInput.drag(from: plan.start, to: plan.end)
                    try Task.checkCancellation()
                    return ToolResult.text("Done.")
                }
            })
    }

    private static func judge(_ drag: Drag) throws -> Risk {
        MacRisk.drag(from: try MacScreen.target(.point(drag.start)).target, to: try MacScreen.target(.point(drag.end)).target)
    }
}
