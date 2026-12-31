import Foundation

/// Something Friday brings up by itself.
public struct Announcement: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case timer, focusEnded, nudge, suggestion, meeting }
    public var kind: Kind
    public var text: String
    /// True when it should only appear as text, such as a meeting during focus mode.
    public var isSilent: Bool
    /// What Claude needs to know to make sense of the user's reply.
    var context: String?
    /// Which suggestion this is, so a "no" can be remembered.
    var suggestion: String?

    init(_ kind: Kind, _ text: String, isSilent: Bool = false, context: String? = nil, suggestion: String? = nil) {
        self.kind = kind
        self.text = text
        self.isSilent = isSilent
        self.context = context
        self.suggestion = suggestion
    }

    /// Friday should listen for a reply afterwards.
    public var wantsReply: Bool { context != nil }
}

/// Waits for a quiet moment, then says things one at a time.
actor Announcer {
    private static let replyWindow: TimeInterval = 180
    private let now: @Sendable () -> Date
    private let isBusy: @Sendable () async -> Bool
    private let say: @Sendable (Announcement) async -> Void
    private var queue: [(item: Announcement, added: Date)] = []
    private var isRunning = false
    private var pending: (item: Announcement, said: Date)?

    init(now: @escaping @Sendable () -> Date, isBusy: @escaping @Sendable () async -> Bool, say: @escaping @Sendable (Announcement) async -> Void) {
        self.now = now
        self.isBusy = isBusy
        self.say = say
    }

    func add(_ item: Announcement) {
        queue.append((item, now()))
        guard !isRunning else { return }
        isRunning = true
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            if await isBusy() {
                try? await Task.sleep(for: .milliseconds(400))
                continue
            }
            let (item, added) = queue.removeFirst()
            // An old nudge or suggestion is just confusing. Timers and meetings still matter.
            let age = now().timeIntervalSince(added)
            if [.nudge, .suggestion].contains(item.kind), age > 45 { continue }
            if item.kind == .meeting, age > 600 { continue }
            if item.wantsReply { pending = (item, now()) }
            await say(item)
        }
        isRunning = false
    }

    /// What the user is probably replying to. Only counts once, and only for a few minutes.
    func takePending() -> Announcement? {
        defer { pending = nil }
        guard let pending, now().timeIntervalSince(pending.said) < Self.replyWindow else { return nil }
        return pending.item
    }
}
