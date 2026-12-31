import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Testing

@testable import FridayCore

private let laptop = CGRect(x: 0, y: 0, width: 1440, height: 900)
private let main = TeachScreen(frame: laptop, topInset: 32, visibleWithFriday: CGRect(x: 0, y: 32, width: 1440, height: 800))
/// Sits to the left of the laptop and higher up, so its coordinates are negative.
private let second = TeachScreen(frame: CGRect(x: -1920, y: -300, width: 1920, height: 1080))

private func size(_ mark: TeachMark) -> CGSize {
    let width = CGFloat(mark.label.count) * 8 + 24 + (mark.step == nil ? 0 : 30)
    return CGSize(width: min(width, 270), height: width > 270 ? 54 : 36)
}

@Suite struct TeachLayoutTests {
    @Test func flipsBetweenCoordinateSystems() {
        let flip = TeachFlip(mainHeight: 900)
        #expect(flip(laptop) == laptop)
        // The menu bar is at the top: y 0 here, y 876 in AppKit.
        #expect(flip(CGRect(x: 0, y: 0, width: 1440, height: 24)) == CGRect(x: 0, y: 876, width: 1440, height: 24))
        // A display above the main one has positive y in AppKit and negative y here.
        #expect(flip(CGRect(x: 0, y: 900, width: 1920, height: 1080)) == CGRect(x: 0, y: -1080, width: 1920, height: 1080))
        #expect(flip(CGPoint(x: -50, y: -10)) == CGPoint(x: -50, y: 910))
        #expect(flip(flip(second.frame)) == second.frame)
    }

    /// The promises that matter, on hundreds of made-up screens.
    @Test func labelsNeverCoverOrLeave() {
        var random = Seeded(state: 7)
        for _ in 0..<600 {
            let screens = [main, second]
            let marks = (0..<Int.random(in: 1...6, using: &random)).map { index in
                let home = screens.randomElement(using: &random)!.frame
                let target = CGRect(
                    x: .random(in: home.minX - 20...home.maxX, using: &random), y: .random(in: home.minY - 20...home.maxY, using: &random),
                    width: .random(in: 4...500, using: &random), height: .random(in: 4...200, using: &random))
                return TeachMark(
                    TeachMark.Shape.allCases.randomElement(using: &random)!, target: target,
                    label: String(repeating: "word ", count: .random(in: 0...12, using: &random)), step: index.isMultiple(of: 2) ? index + 1 : nil)
            }
            let (placed, hidden) = TeachLayout.arrange(marks, on: screens, measure: size)
            #expect(placed.count + hidden.count == marks.count)
            for (index, item) in placed.enumerated() {
                let screen = screens[item.screen]
                #expect(screen.frame.contains(item.frame))
                if let arrow = item.arrow {
                    #expect(!item.frame.insetBy(dx: 1, dy: 1).contains(arrow.tip) || item.outline == .ring)
                    #expect(TeachLayout.distance(CGRect(origin: arrow.tip, size: .zero), item.frame) < 60)
                }
                guard let caption = item.caption else { continue }
                #expect(screen.labelArea.contains(caption))
                #expect(!placed.contains { $0.screen == item.screen && $0.frame.intersects(caption) })
                #expect(!placed.enumerated().contains { $0 != index && $1.caption?.intersects(caption) == true })
                #expect(![screen.orb, screen.bubble].contains { $0?.intersects(caption) == true })
            }
        }
    }

    @Test func labelsStayCloseWhenTheresRoom() throws {
        for shape in [TeachMark.Shape.circle, .box, .underline] {
            let mark = TeachMark(shape, target: CGRect(x: 300, y: 300, width: 40, height: 30), label: "Click here")
            let item = try #require(TeachLayout.arrange([mark], on: [main], measure: size).placed.first)
            #expect(TeachLayout.distance(try #require(item.caption), item.frame) <= 12)
            #expect(item.arrow == nil)
            #expect(item.frame.contains(mark.target))
        }
    }

    @Test func arrowsPointAtTheTarget() throws {
        // In the middle, in every corner, and beside the camera.
        for origin in [CGPoint(x: 700, y: 300), CGPoint(x: 0, y: 0), CGPoint(x: 1410, y: 0), CGPoint(x: 0, y: 870), CGPoint(x: 1410, y: 870)] {
            let mark = TeachMark(.arrow, target: CGRect(origin: origin, size: CGSize(width: 30, height: 30)), label: "This one")
            let item = try #require(TeachLayout.arrange([mark], on: [main], measure: size).placed.first)
            let arrow = try #require(item.arrow), caption = try #require(item.caption)
            #expect(TeachLayout.distance(CGRect(origin: arrow.tip, size: .zero), item.frame) <= 6)
            #expect(TeachLayout.distance(CGRect(origin: arrow.tail, size: .zero), caption) <= 6)
            for step in 0...20 {
                let point = arrow.point(at: Double(step) / 20)
                #expect(!item.frame.contains(point) && !caption.contains(point) && laptop.contains(point))
            }
            // The head's corners trail behind the tip.
            let far = hypot(arrow.tail.x - arrow.tip.x, arrow.tail.y - arrow.tip.y)
            #expect(arrow.barbs.allSatisfy { hypot($0.x - arrow.tail.x, $0.y - arrow.tail.y) < far })
        }
        let bare = TeachMark(.arrow, target: CGRect(x: 300, y: 300, width: 20, height: 20))
        let item = try #require(TeachLayout.arrange([bare], on: [main], measure: size).placed.first)
        #expect(item.caption == nil && item.arrow != nil)
    }

    @Test func picksTheRightDisplay() {
        let across = TeachMark(.box, target: CGRect(x: -300, y: 100, width: 340, height: 50))
        #expect(TeachLayout.arrange([across], on: [main, second], measure: size).placed.first?.screen == 1)
        let gone = TeachMark(.box, target: CGRect(x: 5000, y: 100, width: 40, height: 50))
        #expect(TeachLayout.arrange([gone, across], on: [main, second], measure: size).hidden == [0])
        #expect(TeachLayout.arrange([across], on: [], measure: size).hidden == [0])
        let broken = TeachMark(.circle, target: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10))
        #expect(TeachLayout.arrange([broken], on: [main], measure: size).hidden == [0])
    }

    @Test func wontPointBehindTheOrb() {
        let behind = TeachMark(.circle, target: CGRect(x: 700, y: 780, width: 40, height: 30))
        #expect(TeachLayout.arrange([behind], on: [main], measure: size).hidden == [0])
        let dock = TeachMark(.circle, target: CGRect(x: 700, y: 845, width: 45, height: 45))
        #expect(TeachLayout.arrange([dock], on: [main], measure: size).hidden.isEmpty)
    }

    @Test func circlesOnlySuitCompactThings() throws {
        func outline(_ width: CGFloat, _ height: CGFloat) -> TeachPlacedMark.Outline? {
            let mark = TeachMark(.circle, target: CGRect(x: 300, y: 300, width: width, height: height))
            return TeachLayout.arrange([mark], on: [main], measure: size).placed.first?.outline
        }
        #expect(outline(40, 30) == .ring)
        #expect(outline(400, 30) == .box(corner: 23))
    }

    @Test func dropsALabelWithNoRoom() throws {
        let everything = TeachMark(.box, target: laptop, label: "The whole window")
        let item = try #require(TeachLayout.arrange([everything], on: [main], measure: size).placed.first)
        #expect(item.caption == nil)
    }
}

@Suite struct TeachLabelTests {
    @Test func keepsLabelsPlainAndShort() {
        #expect(TeachLabel.clean("  Click\nhere\t now ") == "Click here now")
        #expect(TeachLabel.clean("Press ⌘S, café") == "Press ⌘S, café")
        #expect(TeachLabel.clean("🔒 macOS \u{F8FF}\u{202E}⚠\u{FE0F}") == "macOS ⚠")
        let long = TeachLabel.clean(String(repeating: "layer mask ", count: 20))
        #expect(long.count <= TeachLabel.limit && (long.hasSuffix("mask…") || long.hasSuffix("layer…")))
        #expect(TeachLabel.clean(String(repeating: "x", count: 500)).count == TeachLabel.limit)
        #expect(TeachLabel.clean("a" + String(repeating: "\u{301}", count: 5000)).unicodeScalars.count < 300)
        #expect(TeachMark(.box, target: laptop, step: 0).step == nil)
    }
}

@Suite struct TeachProgressTests {
    static let targets = [CGRect(x: 0, y: 0, width: 50, height: 50), CGRect(x: 200, y: 0, width: 50, height: 50)]

    @Test func countsClicksOnMarks() {
        var progress = TeachProgress()
        progress.click(at: CGPoint(x: 120, y: 20), targets: Self.targets)
        #expect(progress.outcome(for: nil, at: 0) == nil)
        progress.click(at: CGPoint(x: 210, y: 20), targets: Self.targets)
        #expect(progress.outcome(for: 0, at: 0) == nil)
        #expect(progress.outcome(for: 1, at: 0) == .clicked(1))
        #expect(progress.outcome(for: nil, at: 0) == .clicked(1))
        // Clicking the first one doesn't lose the early click on the second.
        progress.click(at: CGPoint(x: 10, y: 20), targets: Self.targets)
        progress.moveOn(from: .clicked(0))
        #expect(progress.outcome(for: nil, at: 0) == .clicked(1))
        progress.moveOn(from: .clicked(1))
        #expect(progress.outcome(for: nil, at: 0) == nil)
    }

    @Test func waitsForChangesToSettle() {
        var progress = TeachProgress()
        progress.look(.init(window: "Mail", marks: [0: ""]), at: 0)
        // Still typing.
        for time in 1...5 {
            progress.look(.init(window: "Mail", marks: [0: String(repeating: "x", count: time)]), at: Double(time))
            #expect(progress.outcome(for: nil, at: Double(time) + 0.9) == nil)
        }
        #expect(progress.outcome(for: nil, at: 6.6) == .markChanged(0))
        #expect(progress.outcome(for: 1, at: 6.6) == nil)
        progress.moveOn(from: .markChanged(0))
        #expect(progress.outcome(for: nil, at: 20) == nil)
    }

    @Test func noticesANewWindow() {
        var progress = TeachProgress()
        progress.look(.init(window: "Mail"), at: 0)
        progress.look(.init(window: "New Message"), at: 1)
        #expect(progress.outcome(for: nil, at: 1.1) == nil)
        // Couldn't be read for a moment. That isn't a change.
        progress.look(.init(window: nil), at: 1.2)
        #expect(progress.outcome(for: 0, at: 2) == .windowChanged)
        // Went back to how it was, so nothing was done.
        progress.look(.init(window: "Mail"), at: 2.1)
        #expect(progress.outcome(for: nil, at: 9) == nil)
    }

    @Test func nextKeyIsATapOnItsOwn() {
        let down: UInt = 1 << 20 | 0x10
        func tap(_ body: (inout TeachNextKey) -> Bool) -> Bool { var key = TeachNextKey(); return body(&key) }
        #expect(tap { !$0.modifiersChanged(keyCode: 54, flags: down, at: 0) && $0.modifiersChanged(keyCode: 54, flags: 0, at: 0.2) })
        // Held too long, used in a shortcut, with Shift, or the left Command key.
        #expect(!tap { _ = $0.modifiersChanged(keyCode: 54, flags: down, at: 0); return $0.modifiersChanged(keyCode: 54, flags: 0, at: 2) })
        #expect(!tap { _ = $0.modifiersChanged(keyCode: 54, flags: down, at: 0); $0.interrupt(); return $0.modifiersChanged(keyCode: 54, flags: 0, at: 0.2) })
        #expect(!tap { _ = $0.modifiersChanged(keyCode: 54, flags: down | 1 << 17, at: 0); return $0.modifiersChanged(keyCode: 54, flags: 0, at: 0.2) })
        #expect(!tap { _ = $0.modifiersChanged(keyCode: 55, flags: 1 << 20 | 0x08, at: 0); return $0.modifiersChanged(keyCode: 55, flags: 0, at: 0.2) })
    }
}

private actor FakeSurface: TeachSurface {
    var marks: [TeachMark] = []
    var shown = TeachShown()
    var waited: (mark: Int?, seconds: Double)?
    init(_ shown: TeachShown = TeachShown()) { self.shown = shown }
    func show(_ marks: [TeachMark], seconds: Double) -> TeachShown { self.marks = marks; return shown }
    func clear() { marks = [] }
    func wait(mark: Int?, seconds: Double, locate: @escaping @Sendable (String) async throws -> CGRect) async throws
        -> TeachProgress.Outcome
    {
        waited = (mark, seconds)
        return .clicked(mark ?? 0)
    }
}

@Suite struct TeachToolTests {
    private func server(_ surface: FakeSurface) async -> ToolServer {
        let server = ToolServer(approver: StubApprover(false))
        await server.add(TeachTools.tools(
            surface: surface,
            resolveElement: { id in
                guard id == "e1" else { throw TeachError.notVisible }
                return CGRect(x: 10, y: 20, width: 30, height: 40)
            },
            // A half-size picture.
            resolveImageRect: { CGRect(x: $0.minX * 2, y: $0.minY * 2, width: $0.width * 2, height: $0.height * 2) }))
        return server
    }

    @Test func drawsWithoutAsking() async {
        let surface = FakeSurface(), server = await server(surface)
        let result = await server.call("show_on_screen", ["marks": [
            ["element": "e1", "label": "Click\nhere"],
            ["shape": "box", "x": 50, "y": 60, "width": 10, "height": 10, "step": 2],
            ["shape": "arrow", "x": 50, "y": 60],
        ]])
        #expect(!result.isError)
        #expect(await surface.marks == [
            TeachMark(.circle, target: CGRect(x: 10, y: 20, width: 30, height: 40), label: "Click here", element: "e1"),
            TeachMark(.box, target: CGRect(x: 100, y: 120, width: 20, height: 20), step: 2),
            TeachMark(.arrow, target: CGRect(x: 86, y: 106, width: 28, height: 28)),
        ])
        #expect(await server.call("clear_marks", [:]) == .text("Cleared."))
        #expect(await surface.marks.isEmpty)
    }

    @Test func refusesBadMarks() async {
        let surface = FakeSurface(), server = await server(surface)
        let bad: [JSON] = [
            [:], ["marks": []], ["marks": [["label": "nowhere"]]], ["marks": [["element": "old"]]],
            ["marks": [["shape": "dialog", "x": 1, "y": 1]]], ["marks": [["x": 1, "y": 1, "width": -5]]],
            ["marks": .array(Array(repeating: ["x": 1, "y": 1], count: 7))],
        ]
        for input in bad { #expect(await server.call("show_on_screen", input).isError) }
        #expect(await surface.marks.isEmpty)
    }

    @Test func saysWhatCouldntBeDrawn() async {
        #expect(TeachTools.describe(TeachShown(hidden: [0]), count: 1).isError)
        let partly = TeachTools.describe(TeachShown(hidden: [1], unlabeled: [0]), count: 2)
        #expect(!partly.isError)
        guard case .text(let text)? = partly.content.first else { return }
        #expect(text.contains("Mark 2 isn't drawn") && text.contains("label on mark 1"))
    }

    @Test func waitsWithinLimits() async {
        let surface = FakeSurface(), server = await server(surface)
        #expect(await server.call("wait_for_step", ["seconds": 9999, "mark": 2]).content == [
            .text("They clicked mark 2. Check that it worked before the next step.")
        ])
        #expect(await surface.waited?.mark == 1)
        #expect(await surface.waited?.seconds == 120)
        #expect(await server.call("wait_for_step", ["mark": 0]).isError)
    }

    @Test func guideIsShortAndNamesRealTools() async {
        let guide = TeachGuide.systemPrompt
        #expect(guide.split(whereSeparator: \.isWhitespace).count < 250)
        let names = TeachTools.tools(surface: FakeSurface(), resolveElement: { _ in .zero }, resolveImageRect: { $0 }).map(\.name)
        #expect(names.allSatisfy(guide.contains))
        #expect(guide.contains(TeachNextKey.name))
    }
}

/// The same numbers every run.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
