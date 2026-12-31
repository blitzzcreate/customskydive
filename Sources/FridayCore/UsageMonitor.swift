import Foundation

/// How much of one Claude plan limit is used up.
public struct PlanUsage: Equatable, Sendable {
    public var window: String
    /// 0 to 1.
    public var fraction: Double
    public var resetsAt: Date?

    public init(window: String, fraction: Double, resetsAt: Date?) {
        self.window = window
        self.fraction = fraction
        self.resetsAt = resetsAt
    }
}

/// Warns at 80% and 95%, once each per limit period.
public struct UsageMonitor: Sendable {
    private var warned: [String: Double] = [:]
    public init() {}

    public mutating func warning(for usage: PlanUsage) -> String? {
        guard let level = [0.95, 0.8].first(where: { usage.fraction >= $0 }) else { return nil }
        let key = "\(usage.window)|\(usage.resetsAt?.timeIntervalSince1970 ?? 0)"
        guard level > warned[key, default: 0] else { return nil }
        warned[key] = level
        let name = switch usage.window {
        case "five_hour": "five-hour"
        case "seven_day": "weekly"
        default: usage.window.replacingOccurrences(of: "_", with: " ")
        }
        return "You've used \(Int((usage.fraction * 100).rounded(.down)))% of your \(name) Claude limit."
    }
}
