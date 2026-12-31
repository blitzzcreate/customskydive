/// What Friday is doing right now. The orb's color follows this.
public enum OrbState: String, CaseIterable, Sendable {
    case loading, idle, listening, thinking, speaking, needsApproval, error

    /// True when Escape or a click on the orb should stop something.
    public var isBusy: Bool {
        switch self {
        case .listening, .thinking, .speaking, .needsApproval: true
        case .loading, .idle, .error: false
        }
    }
}
