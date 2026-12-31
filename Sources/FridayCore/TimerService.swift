import Foundation

public struct FridayTimer: Codable, Equatable, Sendable {
    public var id = UUID()
    /// What it's for, such as "pasta". Empty when the user didn't say.
    public var label: String
    /// Nil for an alarm set to a clock time.
    public var length: TimeInterval?
    public var ends: Date

    func matches(_ text: String) -> Bool {
        let wanted = RoutineText.key(text)
        if !label.isEmpty, RoutineText.key(label) == wanted || wanted.contains(RoutineText.key(label)) { return true }
        return length != nil && TimerDuration.parse(text) == length
    }

    func summary(now: Date, calendar: Calendar) -> String {
        let name = label.isEmpty ? "" : " for \(label)"
        guard let length else {
            let day = calendar.isDate(ends, inSameDayAs: now) ? "" : " on \(ends.formatted(Self.day(calendar)))"
            return "Alarm\(name) at \(RoutineText.time(ends, calendar))\(day)"
        }
        return "\(TimerDuration.spoken(length)) timer\(name), \(TimerDuration.spoken(max(1, ends.timeIntervalSince(now)))) left"
    }

    private static func day(_ calendar: Calendar) -> Date.FormatStyle {
        Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).month(.wide).day()
    }

    /// What Friday says when it ends. `now` is well after `ends` if Friday or the Mac was off.
    func announcement(honorific: String, now: Date, calendar: Calendar) -> String {
        let late = now.timeIntervalSince(ends) > 90
        let time = RoutineText.time(ends, calendar)
        guard let length else {
            if late { return "Your \(time) alarm\(label.isEmpty ? "" : " for \(label)") went off while I was away, \(honorific)." }
            return "It's \(time), \(honorific).\(label.isEmpty ? "" : " Time for \(label).")"
        }
        if late {
            let subject = label.isEmpty ? TimerDuration.up(length, late: true) : "Your \(label) timer finished"
            return "\(subject) at \(time), while I was away, \(honorific)."
        }
        return label.isEmpty ? "\(TimerDuration.up(length)), \(honorific)." : "Your \(label) timer is done, \(honorific)."
    }
}

/// Timers and alarms. They're saved, so they still go off after Friday restarts.
public actor TimerService {
    private static let most = 50
    private let file: RoutineFile
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let onEnd: @Sendable (FridayTimer) async -> Void
    private var waiting: Task<Void, Never>?
    private var started = false

    init(folder: URL, now: @escaping @Sendable () -> Date, calendar: Calendar, onEnd: @escaping @Sendable (FridayTimer) async -> Void) {
        file = RoutineFile(folder, "timers.json")
        self.now = now
        self.calendar = calendar
        self.onEnd = onEnd
    }

    /// Picks up saved timers. Any that ended while Friday was off are announced now.
    public func start() async {
        started = true
        await check()
    }

    public func all() throws -> [FridayTimer] { try (file.load([FridayTimer].self) ?? []).sorted { $0.ends < $1.ends } }

    func add(label: String, length: TimeInterval?, ends: Date) throws -> FridayTimer {
        var timers = try all()
        guard timers.count < Self.most else { throw RoutineError("There are already \(Self.most) timers. Cancel some first.") }
        let label = String(RoutineText.oneLine(label).prefix(60))
        let timer = FridayTimer(label: MemoryFilter.problem(in: label) == nil ? label : "", length: length, ends: ends)
        timers.append(timer)
        try file.save(timers)
        schedule()
        return timer
    }

    /// Nil cancels the only one there is. "all" cancels everything.
    func cancel(_ which: String?) throws -> [FridayTimer] {
        let timers = try all()
        guard !timers.isEmpty else { throw RoutineError("There are no timers running.") }
        let found: [FridayTimer]
        if let which, ["all", "alltimers", "everything"].contains(RoutineText.key(which)) {
            found = timers
        } else if let which, !which.isEmpty {
            let time = TimerDuration.clockTime(which, now: now(), calendar: calendar)
            found = timers.filter { $0.matches(which) || ($0.length == nil && $0.ends == time) }
            guard found.count == 1 else { throw RoutineError(question(found.isEmpty ? timers : found)) }
        } else {
            guard timers.count == 1 else { throw RoutineError(question(timers)) }
            found = timers
        }
        try file.save(timers.filter { !found.contains($0) })
        schedule()
        return found
    }

    private func question(_ timers: [FridayTimer]) -> String {
        "Which one: \(timers.map { $0.summary(now: now(), calendar: calendar) }.joined(separator: "; "))?"
    }

    /// Announces anything that's due. Also worth calling when the Mac wakes.
    public func check() async {
        guard started, let timers = try? all() else { return }
        let date = now()
        let ended = timers.filter { $0.ends <= date }
        if !ended.isEmpty {
            // If this can't be saved they'd repeat forever, so leave them.
            guard (try? file.save(timers.filter { $0.ends > date })) != nil else { return }
        }
        schedule()
        // Nobody needs yesterday's pasta timer.
        for timer in ended where date.timeIntervalSince(timer.ends) < 86_400 { await onEnd(timer) }
    }

    private func schedule() {
        waiting?.cancel()
        waiting = nil
        guard started, let next = try? all().first else { return }
        // Wakes at least once a minute, in case the clock changes.
        let wait = min(60, max(0.05, next.ends.timeIntervalSince(now())))
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.fire()
        }
    }

    private func fire() async {
        waiting = nil
        await check()
    }
}
