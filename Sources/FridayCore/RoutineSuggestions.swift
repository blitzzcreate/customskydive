import Foundation

/// An upcoming calendar event, for nudges before it starts.
public struct RoutineEvent: Equatable, Sendable {
    public var id: String
    public var title: String
    public var start: Date
    public var isAllDay: Bool
    public init(id: String, title: String, start: Date, isAllDay: Bool = false) {
        self.id = id
        self.title = title
        self.start = start
        self.isAllDay = isAllDay
    }
}

/// Learns when the user usually does things, and offers them around that time. Kept deliberately rare.
struct SuggestionRules: Codable, Equatable, Sendable {
    static let mostPerDay = 2
    static let gap: TimeInterval = 3 * 3600
    static let ignoredTooOften = 3
    private static let memory: TimeInterval = 28 * 86_400

    /// When each habit happened, such as "focus" or "command:homework mode".
    private(set) var habits: [String: [Date]] = [:]
    private(set) var offers: [Offer] = []
    private(set) var declined: Set<String> = []
    private(set) var ignored: [String: Int] = [:]
    private var remindedEvents: [String: Date] = [:]

    struct Offer: Codable, Equatable, Sendable { var habit: String; var date: Date }

    mutating func record(_ habit: String, at date: Date) {
        habits[habit, default: []].append(date)
        ignored[habit] = nil
        habits = habits.mapValues { $0.filter { date.timeIntervalSince($0) < Self.memory }.suffix(60) }.filter { !$0.value.isEmpty }
    }

    /// A habit worth offering now, or nil. The caller checks that it's a good moment.
    func due(at now: Date, calendar: Calendar) -> String? {
        let today = RoutineDay.key(now, calendar)
        guard offers.filter({ RoutineDay.key($0.date, calendar) == today }).count < Self.mostPerDay,
            !offers.contains(where: { now.timeIntervalSince($0.date) < Self.gap })
        else { return nil }
        return habits.keys.sorted().first { habit in
            guard !declined.contains(habit), ignored[habit, default: 0] < Self.ignoredTooOften,
                !offers.contains(where: { $0.habit == habit && RoutineDay.key($0.date, calendar) == today })
            else { return false }
            return isUsualTime(for: habits[habit]!, now: now, calendar: calendar)
        }
    }

    /// On at least three days like this one in three weeks, all at about this time, and not yet today.
    private func isUsualTime(for dates: [Date], now: Date, calendar: Calendar) -> Bool {
        let today = RoutineDay.key(now, calendar)
        guard !dates.contains(where: { RoutineDay.key($0, calendar) == today }) else { return false }
        let recent = dates.filter {
            now.timeIntervalSince($0) < 21 * 86_400 && calendar.isDateInWeekend($0) == calendar.isDateInWeekend(now)
        }
        guard recent.contains(where: { now.timeIntervalSince($0) < 7 * 86_400 }) else { return false }
        func minutes(_ date: Date) -> Int { calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date) }
        let times = recent.map(minutes).sorted()
        let usual = times[times.count / 2]
        let days = Set(recent.filter { abs(minutes($0) - usual) <= 30 }.map { RoutineDay.key($0, calendar) })
        return days.count >= 3 && (-5...20).contains(minutes(now) - usual)
    }

    mutating func offered(_ habit: String, at date: Date) {
        offers.append(Offer(habit: habit, date: date))
        offers = offers.filter { date.timeIntervalSince($0.date) < 7 * 86_400 }
        // Doing it, or saying no, clears this again.
        ignored[habit, default: 0] += 1
    }

    /// A no is final until the user asks for suggestions again.
    mutating func decline(_ habit: String) { declined.insert(habit) }

    mutating func startOver() {
        declined = []
        ignored = [:]
    }

    /// Meetings starting within ten minutes that haven't been mentioned yet.
    mutating func meetingsToMention(_ events: [RoutineEvent], now: Date) -> [RoutineEvent] {
        remindedEvents = remindedEvents.filter { now.timeIntervalSince($0.value) < 86_400 }
        let soon = events.filter { event in
            let wait = event.start.timeIntervalSince(now)
            return !event.isAllDay && wait > 30 && wait <= 600 && remindedEvents[Self.key(event)] == nil
        }.sorted { $0.start < $1.start }
        for event in soon { remindedEvents[Self.key(event)] = now }
        return soon
    }

    /// Includes the time, so a meeting that moves is mentioned again.
    private static func key(_ event: RoutineEvent) -> String { "\(event.id)|\(event.start.timeIntervalSince1970)" }
}

actor SuggestionStore {
    private let file: RoutineFile
    init(folder: URL) { file = RoutineFile(folder, "suggestions.json") }

    func get() -> SuggestionRules { (try? file.load(SuggestionRules.self)) ?? SuggestionRules() }

    @discardableResult
    func change<Result: Sendable>(_ body: @Sendable (inout SuggestionRules) -> Result) -> Result {
        var rules = get()
        let before = rules
        let result = body(&rules)
        if rules != before { try? file.save(rules) }
        return result
    }
}
