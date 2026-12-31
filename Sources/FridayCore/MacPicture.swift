import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A screenshot, and where on the screens it came from.
///
/// Pictures count pixels from their top left. The screen counts points from the top left of the main display,
/// so displays to the left or above have negative numbers. A Retina display has two pixels per point.
public struct MacPicture: Equatable, Sendable {
    public static let longestSide = 1400.0

    public var id: String
    /// The part of the screen it shows, in points.
    public var area: CGRect
    public var width: Int
    public var height: Int

    /// - Parameter pixelsPerPoint: The display's own scale. The picture is never larger than the real thing.
    public init(id: String, area: CGRect, pixelsPerPoint: Double) {
        self.id = id
        self.area = area
        let longest = max(area.width, area.height, 1)
        let scale = min(max(pixelsPerPoint, 1), Self.longestSide / longest)
        width = max(1, Int((area.width * scale).rounded()))
        height = max(1, Int((area.height * scale).rounded()))
    }

    /// The screen point at the middle of a pixel. Nil outside the picture.
    public func screenPoint(x: Double, y: Double) -> CGPoint? {
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return nil }
        return CGPoint(
            x: area.minX + (x + 0.5) * area.width / Double(width), y: area.minY + (y + 0.5) * area.height / Double(height))
    }

    public var explanation: String {
        "Picture \(id), \(width) by \(height) pixels. To act on a spot, give picture \"\(id)\" with x and y in this picture's pixels, counted from its top left corner."
    }

    /// The display that shows most of a window.
    public static func display(for window: CGRect, among displays: [CGRect]) -> Int? {
        func overlap(_ display: CGRect) -> Double {
            let shared = display.intersection(window)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let best = displays.indices.max(by: { overlap(displays[$0]) < overlap(displays[$1]) }), overlap(displays[best]) > 0
        else { return nil }
        return best
    }
}
