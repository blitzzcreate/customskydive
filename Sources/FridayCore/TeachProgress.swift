import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Works out whether the user has done the step they were shown. It's fed clicks, keys and
/// glances at the screen from the moment the marks appear, so acting quickly still counts.
/// Times are in seconds, from any steady clock.
public struct TeachProgress: Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The number is the mark's position in the list, from 0.
        case clicked(Int)
        case markChanged(Int)
        case windowChanged
        case next
        case cleared
        case timedOut
    }

    /// Short descriptions of what's on screen. Only ever compared, never shown or sent anywhere.
    public struct Glance: Equatable, Sendable {
        /// The app and window in front. Nil if that couldn't be read.
        public var window: String?
        /// What's under each mark, by position in the list.
        public var marks: [Int: String]
        public init(window: String? = nil, marks: [Int: String] = [:]) {
            self.window = window
            self.marks = marks
        }
    }

    /// Notices when something ends up different and stays that way. Half-typed text and
    /// playing videos keep changing, so they don't count until they settle.
    private struct Watched {
        var first: String
        var latest: String
        var since: Double
        func hasChanged(for seconds: Double, at now: Double) -> Bool { latest != first && now - since >= seconds }
    }

    static let windowSettles = 0.6, markSettles = 1.5
    private static let window = -1
    private var watched: [Int: Watched] = [:]
    private var clicks: Set<Int> = []
    private var saidNext = false

    public init() {}

    public mutating func click(at point: CGPoint, targets: [CGRect]) {
        for (index, target) in targets.enumerated() where target.insetBy(dx: -4, dy: -4).contains(point) {
            clicks.insert(index)
        }
    }

    public mutating func next() { saidNext = true }

    public mutating func look(_ glance: Glance, at now: Double) {
        var seen = glance.marks
        seen[Self.window] = glance.window
        for (key, value) in seen {
            if watched[key] == nil {
                watched[key] = Watched(first: value, latest: value, since: now)
            } else if watched[key]?.latest != value {
                watched[key]?.latest = value
                watched[key]?.since = now
            }
        }
    }

    /// What has happened so far, or nil if nothing has. `mark` ignores clicks and changes on the others.
    public func outcome(for mark: Int?, at now: Double) -> Outcome? {
        func counts(_ index: Int) -> Bool { mark == nil || mark == index }
        if let index = clicks.filter(counts).min() { return .clicked(index) }
        if saidNext { return .next }
        let changed = watched.keys.sorted().filter { $0 != Self.window && counts($0) }
            .first { watched[$0]!.hasChanged(for: Self.markSettles, at: now) }
        if let changed { return .markChanged(changed) }
        if watched[Self.window]?.hasChanged(for: Self.windowSettles, at: now) == true { return .windowChanged }
        return nil
    }

    /// Call after reporting an outcome, so the next wait looks for something new.
    /// Early clicks on other marks are kept.
    public mutating func moveOn(from outcome: Outcome) {
        if case .clicked(let index) = outcome { clicks.remove(index) }
        saidNext = false
        watched = watched.mapValues { Watched(first: $0.latest, latest: $0.latest, since: $0.since) }
    }
}

/// Tapping the right Command key on its own means "next". By itself it does nothing in any app,
/// and Friday already uses the key beside it for talking.
public struct TeachNextKey: Sendable {
    public static let name = "the right Command key"
    private static let keyCode = 54
    private static let rightCommand: UInt = 0x10, leftCommand: UInt = 0x08  // NX_DEVICERCMDKEYMASK, NX_DEVICELCMDKEYMASK
    private static let otherModifiers: UInt = 0b111 << 17  // Shift, Control, Option
    private static let longestTap = 0.5
    private var pressedAt: Double?

    public init() {}

    /// Takes a change in the modifier keys. True when it completes a tap.
    public mutating func modifiersChanged(keyCode: Int, flags: UInt, at now: Double) -> Bool {
        let started = pressedAt
        pressedAt = nil
        guard keyCode == Self.keyCode, flags & (Self.otherModifiers | Self.leftCommand) == 0 else { return false }
        if flags & Self.rightCommand != 0 {
            pressedAt = now
            return false
        }
        return started.map { now - $0 <= Self.longestTap } ?? false
    }

    /// Another key or the mouse was used too, so this is a shortcut.
    public mutating func interrupt() { pressedAt = nil }
}
