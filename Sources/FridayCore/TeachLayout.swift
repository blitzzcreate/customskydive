import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Converts between AppKit's screen coordinates (y goes up from the bottom of the main display) and
/// the ones used here (y goes down from its top). The same flip works both ways, on every display.
public struct TeachFlip: Sendable {
    /// Height of the display that holds the menu bar: `NSScreen.screens[0].frame.height`.
    public var mainHeight: CGFloat
    public init(mainHeight: CGFloat) { self.mainHeight = mainHeight }

    public func callAsFunction(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    public func callAsFunction(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: mainHeight - point.y) }
}

/// One display, and the parts of it to leave alone.
public struct TeachScreen: Equatable, Sendable {
    public var frame: CGRect
    /// Where labels may go. Leaves out the strip beside the camera, where they'd be hidden.
    public var labelArea: CGRect
    /// Nothing at all is drawn here: Friday's orb.
    public var orb: CGRect?
    /// Labels stay out of here: Friday's speech bubble, buttons and approval questions.
    public var bubble: CGRect?

    /// `visible` is the display without its menu bar and Dock. Give it only for the display Friday is on.
    public init(frame: CGRect, topInset: CGFloat = 0, visibleWithFriday visible: CGRect? = nil) {
        self.frame = frame
        labelArea = CGRect(x: frame.minX, y: frame.minY + topInset, width: frame.width, height: frame.height - topInset)
            .insetBy(dx: 8, dy: 8)
        guard let visible else { return }
        // The same sizes the orb's window uses, plus a little room.
        func zone(_ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: visible.midX - width / 2, y: visible.maxY - height, width: width, height: height)
        }
        orb = zone(132, 124)
        bubble = zone(452, 432)
    }
}

/// A mark with everything worked out, ready to draw.
public struct TeachPlacedMark: Equatable, Sendable {
    public enum Outline: Equatable, Sendable {
        case ring, box(corner: CGFloat), line, none
    }
    /// Where it was in the list.
    public var index: Int
    public var mark: TeachMark
    /// Which of the given screens it's on.
    public var screen: Int
    /// The space the drawing takes up around the target.
    public var frame: CGRect
    public var outline: Outline
    /// Where the label goes. Nil if there's no label, or no room for one.
    public var caption: CGRect?
    public var arrow: TeachArrow?
}

public enum TeachLayout {
    /// Works out where everything goes. Marks that can't be seen come back in `hidden`, by position in the list.
    /// `measure` gives the size of a mark's label, including its padding.
    public static func arrange(
        _ marks: [TeachMark], on screens: [TeachScreen], measure: (TeachMark) -> CGSize
    ) -> (placed: [TeachPlacedMark], hidden: [Int]) {
        var placed: [TeachPlacedMark] = [], hidden: [Int] = []
        for (index, mark) in marks.enumerated() {
            if let result = outline(mark, index, on: screens) { placed.append(result) } else { hidden.append(index) }
        }
        // Labels come second, so none of them covers another mark.
        for index in placed.indices {
            let item = placed[index]
            guard item.mark.hasCaption || item.mark.shape == .arrow else { continue }
            let screen = screens[item.screen]
            let neighbors = placed.filter { $0.screen == item.screen }
            let taken = neighbors.map(\.frame) + neighbors.compactMap { $0.caption?.insetBy(dx: -6, dy: -6) }
                + [screen.orb, screen.bubble].compactMap { $0 }
            let isArrow = item.mark.shape == .arrow
            let size = item.mark.hasCaption ? measure(item.mark) : CGSize(width: 2, height: 2)
            guard let spot = spot(for: size, beside: item.frame, gap: isArrow ? 60 : 10, in: screen.labelArea, avoiding: taken)
            else { continue }
            if item.mark.hasCaption { placed[index].caption = spot }
            // A label that had to go further away gets a line back to what it's about.
            if isArrow || distance(spot, item.frame) > 34 {
                placed[index].arrow = TeachArrow(from: spot, to: item.frame, isRound: item.outline == .ring, within: screen.frame)
            }
        }
        return (placed, hidden)
    }

    private static func outline(_ mark: TeachMark, _ position: Int, on screens: [TeachScreen]) -> TeachPlacedMark? {
        let target = mark.target
        guard [target.minX, target.minY, target.width, target.height].allSatisfy(\.isFinite) else { return nil }
        func shared(_ screen: TeachScreen) -> CGFloat {
            let part = screen.frame.intersection(target)
            return part.isNull ? 0 : part.width * part.height
        }
        guard let index = screens.indices.max(by: { shared(screens[$0]) < shared(screens[$1]) }), shared(screens[index]) > 0
        else { return nil }
        let screen = screens[index]
        let seen = screen.frame.intersection(target)
        if let orb = screen.orb, orb.contains(CGPoint(x: seen.midX, y: seen.midY)) { return nil }

        // Keeps the whole line on screen.
        let edge = screen.frame.insetBy(dx: 2, dy: 2)
        func padded(_ amount: CGFloat) -> CGRect { seen.insetBy(dx: -amount, dy: -amount).intersection(edge) }
        var frame: CGRect, outline: TeachPlacedMark.Outline
        switch mark.shape {
        case .circle:
            let size = hypot(seen.width, seen.height) + 10
            let ring = CGRect(x: seen.midX - size / 2, y: seen.midY - size / 2, width: size, height: size)
            let isLong = max(seen.width, seen.height) > 1.8 * min(seen.width, seen.height)
            if !isLong, edge.contains(ring) {
                (frame, outline) = (ring, .ring)
            } else {
                // A true circle around something long would take in its neighbors too.
                frame = padded(8)
                outline = .box(corner: min(frame.width, frame.height) / 2)
            }
        case .box:
            frame = padded(6)
            outline = .box(corner: min(10, frame.width / 2, frame.height / 2))
        case .underline:
            frame = CGRect(x: seen.minX, y: seen.minY, width: seen.width, height: seen.height + 6).intersection(edge)
            outline = .line
        case .arrow:
            frame = padded(4)
            outline = .none
        }
        // A sliver at the very edge can end up with nothing to draw.
        guard !frame.isNull, frame.width > 0, frame.height > 0 else { return nil }
        return TeachPlacedMark(index: position, mark: mark, screen: index, frame: frame, outline: outline)
    }

    /// The closest free place next to `target`: below if possible, then above, right and left.
    private static func spot(
        for size: CGSize, beside target: CGRect, gap: CGFloat, in area: CGRect, avoiding taken: [CGRect]
    ) -> CGRect? {
        guard size.width <= area.width, size.height <= area.height else { return nil }
        func free(_ x: CGFloat, _ y: CGFloat) -> CGRect? {
            let rect = CGRect(
                x: min(max(x, area.minX), area.maxX - size.width), y: min(max(y, area.minY), area.maxY - size.height),
                width: size.width, height: size.height)
            return taken.contains { $0.intersects(rect) } ? nil : rect
        }
        let columns = [target.midX - size.width / 2, target.minX, target.maxX - size.width]
        let rows = [target.midY - size.height / 2, target.minY, target.maxY - size.height]
        for extra in [0, 24, 60, 110] as [CGFloat] {
            let gap = gap + extra
            for x in columns { if let rect = free(x, target.maxY + gap) { return rect } }
            for x in columns { if let rect = free(x, target.minY - gap - size.height) { return rect } }
            for y in rows { if let rect = free(target.maxX + gap, y) { return rect } }
            for y in rows { if let rect = free(target.minX - gap - size.width, y) { return rect } }
        }
        var best: (rect: CGRect, away: CGFloat)?
        for y in stride(from: area.minY, through: area.maxY - size.height, by: 16) {
            for x in stride(from: area.minX, through: area.maxX - size.width, by: 16) {
                guard let rect = free(x, y) else { continue }
                let away = distance(rect, target)
                if away < best?.away ?? .infinity { best = (rect, away) }
            }
        }
        return best?.rect
    }

    /// The gap between two boxes, or 0 if they touch.
    static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(max(0, a.minX - b.maxX, b.minX - a.maxX), max(0, a.minY - b.maxY, b.minY - a.maxY))
    }
}

/// A gently curved arrow. It stops just short of what it points at.
public struct TeachArrow: Equatable, Sendable {
    public var tail: CGPoint
    public var control: CGPoint
    public var tip: CGPoint
    /// The two back corners of the arrowhead.
    public var barbs: [CGPoint]

    init(from label: CGRect, to target: CGRect, isRound: Bool, within screen: CGRect) {
        let start = CGPoint(x: label.midX, y: label.midY)
        // Aims at the nearest part of a wide target, not always its middle.
        let core = target.insetBy(dx: target.width * 0.3, dy: target.height * 0.3)
        let aim = isRound
            ? CGPoint(x: target.midX, y: target.midY)
            : CGPoint(x: min(max(start.x, core.minX), core.maxX), y: min(max(start.y, core.minY), core.maxY))
        let length = max(hypot(start.x - aim.x, start.y - aim.y), 0.001)
        let back = CGPoint(x: (start.x - aim.x) / length, y: (start.y - aim.y) / length)

        let gap = min(4, TeachLayout.distance(label, target) / 4)
        let reach = (isRound ? target.width / 2 : Self.exit(target, from: aim, toward: back)) + gap
        let tip = CGPoint(x: aim.x + back.x * reach, y: aim.y + back.y * reach)
        let leave = Self.exit(label, from: start, toward: CGPoint(x: -back.x, y: -back.y)) + gap
        let tail = CGPoint(x: start.x - back.x * leave, y: start.y - back.y * leave)

        let span = hypot(tail.x - tip.x, tail.y - tip.y)
        func bent(_ amount: CGFloat) -> CGPoint {
            CGPoint(x: (tail.x + tip.x) / 2 - back.y * amount, y: (tail.y + tip.y) / 2 + back.x * amount)
        }
        // Curves whichever way keeps it on screen and off the target, or stays straight.
        let bend = min(26, span * 0.2)
        let control = [bent(bend), bent(-bend)].first { control in
            screen.contains(control) && stride(from: 0.0, through: 1, by: 0.05).allSatisfy {
                let point = Self.point(tail, control, tip, at: $0)
                return !target.contains(point) || isRound && hypot(point.x - aim.x, point.y - aim.y) > target.width / 2
            }
        } ?? bent(0)

        let angle = atan2(tip.y - control.y, tip.x - control.x)
        let size = min(13, max(5, span * 0.4))
        self.tail = tail
        self.control = control
        self.tip = tip
        barbs = [angle + 0.5, angle - 0.5].map { CGPoint(x: tip.x - cos($0) * size, y: tip.y - sin($0) * size) }
    }

    /// A point along the arrow, from 0 at the tail to 1 at the tip.
    public func point(at t: Double) -> CGPoint { Self.point(tail, control, tip, at: t) }

    private static func point(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, at t: Double) -> CGPoint {
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * b.x + t * t * c.x, y: u * u * a.y + 2 * u * t * b.y + t * t * c.y)
    }

    /// How far it is from a point inside `rect` to its edge.
    private static func exit(_ rect: CGRect, from point: CGPoint, toward direction: CGPoint) -> CGFloat {
        let x = direction.x > 0 ? (rect.maxX - point.x) / direction.x : direction.x < 0 ? (rect.minX - point.x) / direction.x : .infinity
        let y = direction.y > 0 ? (rect.maxY - point.y) / direction.y : direction.y < 0 ? (rect.minY - point.y) / direction.y : .infinity
        let result = min(x, y)
        return result.isFinite ? max(0, result) : 0
    }
}
