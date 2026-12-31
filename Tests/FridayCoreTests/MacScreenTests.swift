import Foundation
import Testing

#if canImport(CoreGraphics)
import CoreGraphics
#endif

@testable import FridayCore

@Suite struct MacPictureTests {
    @Test func retinaIsScaledDown() {
        let picture = MacPicture(id: "p1", area: CGRect(x: 0, y: 0, width: 1470, height: 956), pixelsPerPoint: 2)
        #expect(picture.width == 1400 && picture.height == 910)
        let middle = picture.screenPoint(x: 700, y: 455)!
        #expect(abs(middle.x - 735) < 1 && abs(middle.y - 478) < 1)
    }
    @Test func smallWindowsKeepTheirDetail() {
        let picture = MacPicture(id: "p1", area: CGRect(x: 100, y: 50, width: 400, height: 300), pixelsPerPoint: 2)
        #expect(picture.width == 800 && picture.height == 600)
        #expect(MacPicture(id: "p", area: CGRect(x: 0, y: 0, width: 400, height: 300), pixelsPerPoint: 1).width == 400)
        #expect(picture.screenPoint(x: 0, y: 0) == CGPoint(x: 100.25, y: 50.25))
    }
    @Test func displaysToTheLeftAreNegative() {
        let picture = MacPicture(id: "p1", area: CGRect(x: -1920, y: -200, width: 1920, height: 1080), pixelsPerPoint: 1)
        let last = picture.screenPoint(x: Double(picture.width - 1), y: 0)!
        #expect(last.x < 0 && last.x > -2 && last.y < -199)
    }
    @Test func outsideIsNil() {
        let picture = MacPicture(id: "p1", area: CGRect(x: 0, y: 0, width: 100, height: 100), pixelsPerPoint: 1)
        for (x, y) in [(-1.0, 0.0), (100, 5), (5, 100), (.nan, 5)] { #expect(picture.screenPoint(x: x, y: y) == nil) }
    }
    @Test func picksTheDisplayWithMostOfTheWindow() {
        let displays = [CGRect(x: 0, y: 0, width: 1000, height: 800), CGRect(x: 1000, y: 0, width: 1000, height: 800)]
        #expect(MacPicture.display(for: CGRect(x: 900, y: 0, width: 500, height: 500), among: displays) == 1)
        #expect(MacPicture.display(for: CGRect(x: 5000, y: 0, width: 5, height: 5), among: displays) == nil)
    }
}

private final class Item {
    let node: MacNode
    let children: [Item]
    init(_ role: String, _ label: String = "", value: String? = nil, subrole: String = "", frame: CGRect? = nil, in children: [Item] = []) {
        var node = MacNode(role: role, label: label, value: value, frame: frame)
        node.subrole = subrole
        self.node = node
        self.children = children
    }
}

@Suite struct MacOutlineTests {
    private func outline(
        _ root: Item, area: CGRect? = nil, find: String? = nil, limits: MacOutline<Item>.Limits = .init(), clock: @escaping () -> TimeInterval = { 0 }
    ) throws -> MacOutline<Item> {
        try MacOutline(roots: [root], firstID: 5, area: area, find: find, limits: limits, clock: clock, describe: { $0.node }, children: { item, _ in item.children })
    }

    @Test func isCompact() throws {
        let window = Item("AXWindow", "Lunch", in: [
            Item("AXGroup", in: [Item("AXGroup", in: [Item("AXStaticText", value: "Hello there")])]),
            Item("AXButton", in: [Item("AXGroup", in: [Item("AXStaticText", value: "Send")])]),
            Item("AXTextField", "Subject", value: "Tacos"),
            Item("AXCheckBox", "Urgent", value: "1"),
        ])
        let result = try outline(window)
        #expect(result.text == """
            e5 window "Lunch"
             "Hello there"
             e6 button "Send"
             e7 text field "Subject" = "Tacos"
             e8 checkbox "Urgent" (on)

            """)
        #expect(result.elements.map(\.id) == [5, 6, 7, 8])
        #expect(!result.isCut)
    }

    @Test func neverShowsPasswords() throws {
        let window = Item("AXWindow", in: [
            Item("AXTextField", "Login", value: "hunter2", subrole: "AXSecureTextField"), Item("AXTextField", "Password", value: "hunter2"),
        ])
        let text = try outline(window).text
        #expect(!text.contains("hunter2") && text.contains("(hidden)"))
    }

    @Test func skipsWhatIsScrolledAway() throws {
        let area = CGRect(x: 0, y: 0, width: 100, height: 100)
        let window = Item("AXWindow", "W", frame: area, in: [
            Item("AXButton", "Here", frame: CGRect(x: 0, y: 0, width: 10, height: 10)),
            Item("AXButton", "Gone", frame: CGRect(x: 0, y: 900, width: 10, height: 10)),
            Item("AXPopover", frame: CGRect(x: 200, y: 0, width: 50, height: 50), in: [Item("AXButton", "Popped", frame: CGRect(x: 210, y: 5, width: 10, height: 10))]),
            Item("AXScrollArea", frame: CGRect(x: 0, y: 50, width: 50, height: 20), in: [Item("AXButton", "Above", frame: CGRect(x: 0, y: 20, width: 10, height: 10))]),
            // Has no size itself, but what's inside does.
            Item("AXGroup", frame: .zero, in: [Item("AXButton", "Inside", frame: CGRect(x: 5, y: 5, width: 10, height: 10))]),
        ])
        let text = try outline(window, area: area).text
        #expect(text.contains("Here") && text.contains("Inside") && text.contains("Popped"))
        #expect(!text.contains("Gone") && !text.contains("Above"))
    }

    @Test func finds() throws {
        let window = Item("AXWindow", "W", in: [Item("AXButton", "Save"), Item("AXButton", "Send Later")])
        let result = try outline(window, find: "send")
        #expect(result.text == "e5 button \"Send Later\"\n")
        #expect(result.elements.first?.node.label == "Send Later")
    }

    @Test func stopsAtItsLimits() throws {
        let wide = Item("AXWindow", "W", in: (0..<10_000).map { Item("AXButton", "B\($0)") })
        let result = try outline(wide)
        #expect(result.isCut && result.elements.count <= 300 && result.text.count < 15_000)
        var time = 0.0
        let slow = try outline(wide, clock: { time += 0.1; return time })
        #expect(slow.isCut && slow.elements.count < 30)
        var deep = Item("AXButton", "Bottom")
        for _ in 0..<5_000 { deep = Item("AXGroup", in: [deep]) }
        #expect(try outline(deep).visits < 100)
    }

    @Test func cutsLongText() throws {
        let text = try outline(Item("AXTextArea", "Essay", value: String(repeating: "word ", count: 2_000))).text
        #expect(text.count < 800 && text.contains("10000 characters"))
    }
}

@Suite struct MacToolTests {
    private actor Screen {
        var label = "Send"
        var pressed: [String] = []
        func set(_ new: String) { label = new }
        func press(_ label: String) { pressed.append(label) }
    }
    private struct Slow: Approver {
        let answer: @Sendable () async -> Bool
        func approve(_ risk: Risk) async -> Bool { await answer() }
    }

    private func press(_ screen: Screen) -> Tool {
        MacTool.checked(
            "press", "",
            check: { _ in
                let label = await screen.label
                return (.confirm("Press \(label)?"), label)
            },
            run: { label, approved in
                try MacTool.requireSame(approved, .confirm("Press \(await screen.label)?"))
                await screen.press(label)
                return .text("ok")
            })
    }

    @Test func refusesIfTheTargetChangedWhileAsking() async {
        let screen = Screen()
        let server = ToolServer(approver: Slow { await screen.set("Delete"); return true })
        await server.add([press(screen)])
        #expect(await server.call("press", [:]).isError)
        #expect(await screen.pressed.isEmpty)
        // Now it's Delete before and after, so it goes ahead.
        #expect(await !server.call("press", [:]).isError)
        #expect(await screen.pressed == ["Delete"])
    }

    @Test func identicalCallsKeepTheirOwnTargets() async {
        let counter = Counter()
        let tool = MacTool.checked("n", "", check: { _ in (.confirm("?"), await counter.next()) }, run: { number, _ in .text("\(number)") })
        let server = ToolServer(approver: Slow { try? await Task.sleep(for: .milliseconds(20)); return true })
        await server.add([tool])
        var answers: Set<String> = []
        await withTaskGroup(of: ToolResult.self) { group in
            for _ in 0..<20 { group.addTask { await server.call("n", [:]) } }
            for await result in group { if case .text(let text)? = result.content.first { answers.insert(text) } }
        }
        #expect(answers.count == 20)
    }
    private actor Counter {
        var count = 0
        func next() -> Int { count += 1; return count }
    }

    @Test func nothingRunsWithoutACheck() async {
        let tool = MacTool.checked("n", "", check: { _ in (.none, 1) }, run: { _, _ in .text("ran") })
        await #expect(throws: MacError.changed) { try await tool.run([:]) }
    }

    @Test func problemsAreReportedWithoutAsking() async {
        let approver = StubApprover(true)
        let server = ToolServer(approver: approver)
        await server.add([MacTool.checked("n", "", check: { _ -> (Risk, Int) in throw MacError("No screen.") }, run: { _, _ in .text("ran") })])
        #expect(await server.call("n", [:]) == .error("No screen."))
        #expect(await approver.asked.isEmpty)
    }

    @Test func oneAtATime() async throws {
        let turn = MacTurn(), log = Log()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try? await turn.run {
                        await log.add("start")
                        try await Task.sleep(for: .milliseconds(3))
                        await log.add("end")
                    }
                }
            }
        }
        #expect(await log.items == Array(repeating: ["start", "end"], count: 8).flatMap { $0 })
    }
    private actor Log {
        var items: [String] = []
        func add(_ item: String) { items.append(item) }
    }
}
