import Foundation

/// What the user asked Friday to do lately, for the end-of-day recap. Stays on this Mac for three days.
public actor RoutineDayLog {
    struct Entry: Codable, Equatable { var date: Date; var text: String }
    static let days = 3.0
    private static let mostEntries = 600

    private let file: RoutineFile
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    init(folder: URL, now: @escaping @Sendable () -> Date, calendar: Calendar) {
        file = RoutineFile(folder, "day log.json")
        self.now = now
        self.calendar = calendar
    }

    /// Skips anything private.
    func record(_ text: String) {
        let line = String(RoutineText.oneLine(text).prefix(200))
        guard !line.isEmpty, MemoryFilter.problem(in: text) == nil, let entries = try? recent() else { return }
        try? file.save((entries + [Entry(date: now(), text: line)]).suffix(Self.mostEntries))
    }

    /// Today's requests with their times, oldest first.
    func today() -> [String] {
        let today = RoutineDay.key(now(), calendar)
        return ((try? recent()) ?? []).filter { RoutineDay.key($0.date, calendar) == today }
            .map { "\(RoutineText.time($0.date, calendar)): \($0.text)" }
    }

    /// Deletes entries that are too old, even if nothing new is recorded.
    func tidy() {
        guard let all = try? file.load([Entry].self), let kept = try? recent(), kept.count < all.count else { return }
        try? file.save(kept)
    }

    public func clear() throws { try file.save([Entry]()) }

    private func recent() throws -> [Entry] {
        try (file.load([Entry].self) ?? []).filter { now().timeIntervalSince($0.date) < Self.days * 86_400 }
    }
}
