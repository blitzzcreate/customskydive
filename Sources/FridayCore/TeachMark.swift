import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One thing drawn on screen to show the user where to look.
///
/// Everything in the Teach files uses one coordinate system unless it says otherwise: points, with
/// (0, 0) at the top left of the main display and y going down. Accessibility and CGWindow use it too.
public struct TeachMark: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable { case circle, box, underline, arrow }

    public var shape: Shape
    /// The thing being pointed at.
    public var target: CGRect
    public var label: String
    public var step: Int?
    /// Set when the target came from `read_screen`, so the mark can follow it if it moves.
    public var element: String?

    public init(_ shape: Shape, target: CGRect, label: String = "", step: Int? = nil, element: String? = nil) {
        self.shape = shape
        self.target = target
        self.label = TeachLabel.clean(label)
        self.step = step.flatMap { (1...99).contains($0) ? $0 : nil }
        self.element = element
    }

    public var hasCaption: Bool { !label.isEmpty || step != nil }
}

/// Labels are one short run of plain text. Anything that could make one look like part of macOS,
/// such as line breaks, emoji padlocks, or the Apple logo, is taken out.
public enum TeachLabel {
    public static let limit = 60

    public static func clean(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: kept.append(" ")
            case .format, .privateUse, .surrogate, .unassigned: continue
            default:
                // The emoji selector would turn a plain symbol into a picture.
                if !scalar.properties.isEmojiPresentation, scalar.value != 0xFE0F { kept.append(scalar) }
            }
        }
        // Stops a letter with hundreds of accents from towering over the screen.
        kept = String.UnicodeScalarView(kept.prefix(limit * 4))
        let line = String(kept).split(separator: " ").joined(separator: " ")
        guard line.count > limit else { return line }
        let short = line.prefix(limit - 1)
        let atWord = short.lastIndex(of: " ").map { short[..<$0] } ?? short
        return (atWord.count > limit / 2 ? atWord : short) + "…"
    }
}

/// What Claude asked to have drawn, before it's known where things are.
struct TeachRequest: Equatable {
    enum Place: Equatable {
        case element(String)
        /// Pixels in the last screenshot. A point has no width or height.
        case image(CGRect)
    }
    var shape: TeachMark.Shape
    var place: Place
    var label: String
    var step: Int?

    static let mostMarks = 6

    static func parse(_ input: JSON) throws -> [TeachRequest] {
        guard let marks = input["marks"].array, !marks.isEmpty else { throw TeachError.noMarks }
        guard marks.count <= mostMarks else { throw TeachError.tooManyMarks }
        return try marks.map { mark in
            guard let shape = TeachMark.Shape(rawValue: mark["shape"].string ?? "circle") else { throw TeachError.unknownShape }
            let place: Place
            if let element = mark["element"].string, !element.isEmpty {
                place = .element(element)
            } else if let x = mark["x"].double, let y = mark["y"].double {
                let width = mark["width"].double ?? 0, height = mark["height"].double ?? 0
                guard width >= 0, height >= 0 else { throw TeachError.noPlace }
                place = .image(CGRect(x: x, y: y, width: width, height: height))
            } else {
                throw TeachError.noPlace
            }
            return TeachRequest(shape: shape, place: place, label: mark["label"].string ?? "", step: mark["step"].int)
        }
    }
}

public enum TeachError: LocalizedError, Equatable {
    case noMarks, tooManyMarks, unknownShape, noPlace, notVisible, noSuchMark

    public var errorDescription: String? {
        switch self {
        case .noMarks: "Give at least one mark to draw."
        case .tooManyMarks: "That's too many marks at once. Draw \(TeachRequest.mostMarks) or fewer."
        case .unknownShape: "The shape must be circle, box, underline or arrow."
        case .noPlace: "Each mark needs an element id from read_screen, or x and y from look_at_screen."
        case .notVisible: "That isn't on the screen right now. Look at the screen again, then point at what's there."
        case .noSuchMark: "There's no mark with that number on screen. Count from 1 in the order you drew them."
        }
    }
}
