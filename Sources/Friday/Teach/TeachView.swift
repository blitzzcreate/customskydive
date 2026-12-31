import AppKit
import FridayCore
import SwiftUI

@MainActor @Observable
final class TeachModel {
    var placed: [TeachPlacedMark] = []
    var screens: [TeachScreen] = []
    var isVisible = false
    var shownAt = Date.distantPast
    var reduceMotion = false
}

/// The marks on one display.
struct TeachScreenView: View {
    var model: TeachModel
    var index: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: model.reduceMotion || !model.isVisible)) { timeline in
            if model.screens.indices.contains(index) {
                TeachFrame(
                    marks: model.placed.filter { $0.screen == index }, screen: model.screens[index],
                    time: model.reduceMotion ? TeachFrame.settled : timeline.date.timeIntervalSince(model.shownAt))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .opacity(model.isVisible ? 1 : 0)
        .animation(.easeOut(duration: TeachOverlay.fade), value: model.isVisible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One moment of the drawing, in the orb's blue. Only outlines, never filled shapes, so it can't pass for a window.
struct TeachFrame: View {
    var marks: [TeachPlacedMark]
    var screen: TeachScreen
    /// Seconds since the marks appeared.
    var time: Double

    /// A time when everything has finished appearing.
    static let settled = 10.0
    static let main = OrbState.listening.colors.0
    static let accent = OrbState.listening.colors.1

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                context.translateBy(x: -screen.frame.minX, y: -screen.frame.minY)
                if let orb = screen.orb { context.clip(to: Path(orb), options: .inverse) }
                for item in marks { draw(item, in: context) }
            }
            ForEach(marks, id: \.index) { item in
                if let caption = item.caption {
                    let shown = progress(item, delay: 0.25)
                    TeachCaption(mark: item.mark)
                        .frame(width: caption.width, height: caption.height)
                        .scaleEffect(0.92 + 0.08 * shown)
                        .opacity(shown)
                        .position(x: caption.midX - screen.frame.minX, y: caption.midY - screen.frame.minY)
                }
            }
        }
        .frame(width: screen.frame.width, height: screen.frame.height)
    }

    /// From 0 to 1 as a mark draws itself. Later marks start a little later.
    private func progress(_ item: TeachPlacedMark, delay: Double = 0) -> Double {
        let part = min(1, max(0, (time - Double(item.index) * 0.18 - delay) / 0.5))
        return 1 - pow(1 - part, 3)
    }

    private func draw(_ item: TeachPlacedMark, in context: GraphicsContext) {
        let shown = progress(item), frame = item.frame
        guard shown > 0 else { return }
        switch item.outline {
        case .ring:
            line(Path(ellipseIn: frame).trimmedPath(from: 0, to: shown), in: context)
            var arcs = Path()
            let center = CGPoint(x: frame.midX, y: frame.midY), radius = frame.width / 2 + 6
            for part in 0..<3 {
                let start = Angle.degrees(Double(part) * 120 + time * 40)
                let across = CGFloat(cos(start.radians)), down = CGFloat(sin(start.radians))
                arcs.move(to: CGPoint(x: center.x + across * radius, y: center.y + down * radius))
                arcs.addArc(center: center, radius: radius, startAngle: start, endAngle: start + .degrees(46), clockwise: false)
            }
            context.stroke(arcs, with: .color(.black.opacity(0.35 * shown)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            context.stroke(arcs, with: .color(Self.accent.opacity(0.9 * shown)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        case .box(let corner):
            // Closes in from slightly outside, like something locking on.
            let away = (1 - shown) * 14
            let box = frame.insetBy(dx: -away, dy: -away)
            line(Path(roundedRect: box, cornerRadius: corner), in: context, opacity: shown)
            if corner <= 10 { brackets(box, corner: corner, opacity: shown, in: context) }
        case .line:
            var path = Path()
            path.move(to: CGPoint(x: frame.minX, y: frame.maxY - 2))
            path.addLine(to: CGPoint(x: frame.minX + frame.width * shown, y: frame.maxY - 2))
            line(path, in: context)
        case .none: break
        }
        guard let arrow = item.arrow else { return }
        var shaft = Path()
        shaft.move(to: arrow.tail)
        shaft.addQuadCurve(to: arrow.tip, control: arrow.control)
        line(shaft.trimmedPath(from: 0, to: shown), in: context)
        if shown > 0.9 {
            var head = Path()
            head.move(to: arrow.barbs[0])
            head.addLine(to: arrow.tip)
            head.addLine(to: arrow.barbs[1])
            line(head, in: context)
        }
    }

    /// A glowing line with a dark edge, so it shows up on white and on black.
    private func line(_ path: Path, in context: GraphicsContext, opacity: Double = 1) {
        let pulse = 0.5 + 0.5 * sin(time * 2.4)
        let layers: [(Color, CGFloat)] = [
            (Self.main.opacity(0.18 + 0.14 * pulse), 13), (Color.black.opacity(0.5), 6),
            (Self.accent, 3), (Color.white.opacity(0.75), 1),
        ]
        for (color, width) in layers {
            context.stroke(path, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
    }

    private func brackets(_ box: CGRect, corner: CGFloat, opacity: Double, in context: GraphicsContext) {
        let across = min(corner + 10, box.width / 2), down = min(corner + 10, box.height / 2)
        var path = Path()
        let columns: [(CGFloat, CGFloat)] = [(box.minX, 1), (box.maxX, -1)]
        let rows: [(CGFloat, CGFloat)] = [(box.minY, 1), (box.maxY, -1)]
        for (x, right) in columns {
            for (y, below) in rows {
                path.move(to: CGPoint(x: x, y: y + down * below))
                path.addLine(to: CGPoint(x: x, y: y + corner * below))
                path.addQuadCurve(to: CGPoint(x: x + corner * right, y: y), control: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + across * right, y: y))
            }
        }
        context.stroke(path, with: .color(Self.accent.opacity(opacity)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(.white.opacity(0.9 * opacity)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }
}

/// White on near-black, whatever is behind it.
struct TeachCaption: View {
    var mark: TeachMark

    private nonisolated static let badge: CGFloat = 22, spacing: CGFloat = 8, widest: CGFloat = 240
    private nonisolated static let padding = CGSize(width: 12, height: 8)

    var body: some View {
        HStack(spacing: Self.spacing) {
            if let step = mark.step {
                Text(verbatim: "\(step)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: Self.badge, height: Self.badge)
                    .background(TeachFrame.accent, in: Circle())
            }
            if !mark.label.isEmpty {
                Text(verbatim: mark.label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Self.padding.width)
        .padding(.vertical, Self.padding.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.03, green: 0.05, blue: 0.1).opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(LinearGradient(colors: [TeachFrame.accent, TeachFrame.main], startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
        )
        .shadow(color: TeachFrame.main.opacity(0.6), radius: 5)
    }

    /// The size the label needs, with a little slack because SwiftUI wraps slightly differently.
    nonisolated static func size(_ mark: TeachMark) -> CGSize {
        var width: CGFloat = 0, height: CGFloat = 0
        if !mark.label.isEmpty {
            let text = (mark.label as NSString).boundingRect(
                with: NSSize(width: widest, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)])
            width = ceil(text.width) + 6
            height = ceil(text.height) + 2
        }
        if mark.step != nil {
            width += badge + (mark.label.isEmpty ? 0 : spacing)
            height = max(height, badge)
        }
        return CGSize(width: width + padding.width * 2, height: height + padding.height * 2)
    }
}

/// Draws sample marks into a picture, half on white and half on black, to check how they look.
@MainActor
enum TeachPreview {
    static func draw(to url: URL) throws {
        let screen = TeachScreen(frame: CGRect(x: 0, y: 0, width: 1200, height: 750), visibleWithFriday: CGRect(x: 0, y: 24, width: 1200, height: 720))
        let samples = [
            TeachMark(.circle, target: CGRect(x: 130, y: 90, width: 44, height: 36), label: "Click here"),
            TeachMark(.box, target: CGRect(x: 60, y: 260, width: 260, height: 90), label: "Type your title in this box", step: 1),
            TeachMark(.underline, target: CGRect(x: 80, y: 480, width: 210, height: 20), label: "This is the verb"),
            TeachMark(.arrow, target: CGRect(x: 1150, y: 10, width: 24, height: 24), label: "Control Center is up here"),
            TeachMark(.circle, target: CGRect(x: 720, y: 160, width: 260, height: 30), label: "Then pick a layer from this menu", step: 2),
            TeachMark(.box, target: CGRect(x: 900, y: 420, width: 120, height: 60), step: 3),
        ]
        let view = ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                Color.white
                Color(red: 0.08, green: 0.09, blue: 0.12)
            }
            ForEach(samples.indices, id: \.self) { index in
                let target = samples[index].target
                RoundedRectangle(cornerRadius: 5).fill(.gray.opacity(0.45))
                    .frame(width: target.width, height: target.height)
                    .position(x: target.midX, y: target.midY)
            }
            TeachFrame(
                marks: TeachLayout.arrange(samples, on: [screen], measure: TeachCaption.size).placed, screen: screen,
                time: TeachFrame.settled)
            OrbFrame(state: .speaking, level: 0.4, time: 3.7).position(x: 600, y: 683)
        }
        .frame(width: 1200, height: 750)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
