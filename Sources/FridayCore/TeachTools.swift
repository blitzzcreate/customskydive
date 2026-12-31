import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where marks get drawn. The app's overlay is the real one.
public protocol TeachSurface: Sendable {
    /// Replaces whatever is showing. `seconds` is how long until the marks fade by themselves.
    func show(_ marks: [TeachMark], seconds: Double) async -> TeachShown
    func clear() async
    /// Returns when the user does the step or time runs out. `mark` is a position in the list, from 0.
    /// `locate` finds an element again, so marks can follow it.
    func wait(mark: Int?, seconds: Double, locate: @escaping @Sendable (String) async throws -> CGRect) async throws
        -> TeachProgress.Outcome
}

/// What couldn't be drawn, as positions in the list of marks.
public struct TeachShown: Equatable, Sendable {
    public var hidden: [Int]
    public var unlabeled: [Int]
    public init(hidden: [Int] = [], unlabeled: [Int] = []) {
        self.hidden = hidden
        self.unlabeled = unlabeled
    }
}

public enum TeachTools {
    /// Both closures return global screen points with the origin at the top left of the main display,
    /// as Accessibility and CGWindow do. `resolveImageRect` gets pixels in the latest `look_at_screen`
    /// picture; for a single point, the width and height are 0. Either can throw an error worth reading aloud.
    public static func tools(
        surface: some TeachSurface,
        resolveElement: @escaping @Sendable (String) async throws -> CGRect,
        resolveImageRect: @escaping @Sendable (CGRect) async throws -> CGRect
    ) -> [Tool] {
        let show = Tool(
            "show_on_screen",
            """
            Draws marks on top of the user's screen to show them where to look or click. Replaces any marks already \
            there. It only draws: it doesn't click anything. Look at the screen first. Use an element id from \
            read_screen when there is one, otherwise pixels from the latest look_at_screen picture. For something the \
            user should do, draw one mark, say one short sentence, then call wait_for_step.
            """,
            properties: [
                "marks": [
                    "type": "array", "minItems": 1, "maxItems": .number(Double(TeachRequest.mostMarks)),
                    "items": [
                        "type": "object", "additionalProperties": false,
                        "properties": [
                            "shape": [
                                "type": "string", "enum": .array(TeachMark.Shape.allCases.map { .string($0.rawValue) }),
                                "description": "circle for buttons and icons (the default), box for areas and fields, underline for text, arrow for tiny or crowded things.",
                            ],
                            "element": ["type": "string", "description": "Element id from read_screen."],
                            "x": ["type": "number", "description": "Left edge in the screenshot, or the point itself if there's no width and height."],
                            "y": ["type": "number", "description": "Top edge in the screenshot."],
                            "width": ["type": "number"], "height": ["type": "number"],
                            "label": [
                                "type": "string",
                                "description": .string("A few plain words, such as \"Click here\". At most \(TeachLabel.limit) characters."),
                            ],
                            "step": ["type": "integer", "description": "A number to show, when several marks go in order."],
                        ],
                    ],
                ],
                "seconds": ["type": "number", "description": "How long to keep them up, 3 to 120. Normally 30. They stay up during wait_for_step."],
            ],
            required: ["marks"]
        ) { input in
            var marks: [TeachMark] = []
            for request in try TeachRequest.parse(input) {
                try Task.checkCancellation()
                var target: CGRect, element: String?
                switch request.place {
                case .element(let id):
                    target = try await resolveElement(id)
                    element = id
                    guard target.width > 0, target.height > 0 else { throw TeachError.notVisible }
                case .image(let rect):
                    target = try await resolveImageRect(rect)
                    let smallest: CGFloat = rect.width == 0 || rect.height == 0 ? 28 : 8
                    target = target.insetBy(
                        dx: min(0, (target.width - smallest) / 2), dy: min(0, (target.height - smallest) / 2))
                }
                marks.append(TeachMark(request.shape, target: target, label: request.label, step: request.step, element: element))
            }
            try Task.checkCancellation()
            let seconds = min(max(input["seconds"].double ?? 30, 3), 120)
            return describe(await surface.show(marks, seconds: seconds), count: marks.count)
        }

        let clear = Tool("clear_marks", "Removes the marks show_on_screen drew. Use it when a lesson ends or the user moves on.") { _ in
            await surface.clear()
            return .text("Cleared.")
        }

        let wait = Tool(
            "wait_for_step",
            """
            Waits for the user to do the step you just showed them, then says what happened: they clicked a mark, the \
            marked item or the window changed, they tapped \(TeachNextKey.name) for "next", or time ran out. Say what to \
            do before calling this, because you can't talk while waiting. Look at the screen again afterwards to check it worked.
            """,
            properties: [
                "seconds": ["type": "number", "description": "The longest to wait, 5 to 120. Normally 45."],
                "mark": ["type": "integer", "description": "Wait for this mark only, counting from 1 in the order you drew them. Leave it out to accept any."],
            ]
        ) { input in
            let seconds = min(max(input["seconds"].double ?? 45, 5), 120)
            let mark = input["mark"].int.map { $0 - 1 }
            if let mark, mark < 0 { throw TeachError.noSuchMark }
            return .text(describe(try await surface.wait(mark: mark, seconds: seconds, locate: resolveElement), seconds: seconds))
        }
        return [show, clear, wait]
    }

    static func describe(_ shown: TeachShown, count: Int) -> ToolResult {
        guard shown.hidden.count < count else { return .error(TeachError.notVisible.localizedDescription + " It may also be behind Friday's orb.") }
        var parts = ["The marks are up."]
        for index in shown.hidden { parts.append("Mark \(index + 1) isn't drawn: it's off screen or behind Friday's orb.") }
        for index in shown.unlabeled { parts.append("There was no room for the label on mark \(index + 1), so say it instead.") }
        return .text(parts.joined(separator: " "))
    }

    static func describe(_ outcome: TeachProgress.Outcome, seconds: Double) -> String {
        switch outcome {
        case .clicked(let index): "They clicked mark \(index + 1). Check that it worked before the next step."
        case .markChanged(let index): "What's at mark \(index + 1) changed. Look again to see whether the step is done."
        case .windowChanged: "The window in front changed. Look again to see whether the step is done."
        case .next: "They tapped the Next key, so they think it's done. Check, then go on."
        case .cleared: "The marks were cleared, so the user may want to stop. Don't draw again unless they ask."
        case .timedOut: "Nothing happened in \(Int(seconds)) seconds. Ask if they'd like help, or explain it another way."
        }
    }
}
