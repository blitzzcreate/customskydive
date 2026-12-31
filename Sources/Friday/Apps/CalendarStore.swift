import EventKit
import FridayCore

/// Calendar and Reminders through EventKit. Covers every account the user has added to them.
///
/// Not tied to an actor, because EventKit calls back on its own threads.
final class CalendarStore: AppsCalendarStore, @unchecked Sendable {
    private let store = EKEventStore()

    // MARK: - Events

    func events(from: Date, to: Date) async throws -> [AppsEvent] {
        try await allowEvents()
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil)).map(Self.read)
    }

    func event(id: String) async throws -> AppsEvent? {
        try await allowEvents()
        return find(id).map(Self.read)
    }

    func add(_ new: AppsNewEvent) async throws -> String {
        try await allowEvents()
        let event = EKEvent(eventStore: store)
        event.title = new.title
        event.startDate = new.start
        event.endDate = new.end
        event.isAllDay = new.allDay
        event.location = new.location
        event.notes = new.notes
        event.calendar = try calendar(new.calendar, for: .event)
        if let minutes = new.alertMinutes { event.addAlarm(EKAlarm(relativeOffset: Double(minutes) * -60)) }
        let frequencies: [String: EKRecurrenceFrequency] = ["daily": .daily, "weekly": .weekly, "monthly": .monthly, "yearly": .yearly]
        if let frequency = new.repeats.flatMap({ frequencies[$0] }) {
            event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: frequency, interval: 1, end: nil))
        }
        try store.save(event, span: .thisEvent, commit: true)
        return event.calendar?.title ?? "usual"
    }

    func deleteEvent(id: String, andLater: Bool) async throws {
        try await allowEvents()
        guard let event = find(id) else { throw AppsError("That event isn't on the calendar any more.") }
        try store.remove(event, span: andLater ? .futureEvents : .thisEvent, commit: true)
    }

    /// Looks near the start time, since every date of a repeating event has the same identifier.
    private func find(_ id: String) -> EKEvent? {
        guard let (identifier, start) = AppsEvent.parts(of: id) else { return nil }
        let nearby = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: start.addingTimeInterval(60), calendars: nil)
        return store.events(matching: nearby).first {
            $0.eventIdentifier == identifier && abs($0.startDate.timeIntervalSince(start)) < 2
        }
    }

    private static func read(_ event: EKEvent) -> AppsEvent {
        AppsEvent(
            id: AppsEvent.id(event.eventIdentifier ?? "", start: event.startDate), title: event.title ?? "Untitled",
            start: event.startDate, end: event.endDate, allDay: event.isAllDay, calendar: event.calendar?.title ?? "Unknown",
            location: event.location ?? "", notes: event.notes ?? "",
            invited: (event.attendees ?? []).filter { !$0.isCurrentUser && $0.participantType == .person }.count,
            repeats: event.hasRecurrenceRules)
    }

    // MARK: - Reminders

    func reminders() async throws -> [AppsReminder] {
        try await allowReminders()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            // Copied inside the callback, so EventKit's objects don't cross threads.
            _ = store.fetchReminders(matching: predicate) { found in
                continuation.resume(returning: (found ?? []).map(Self.read))
            }
        }
    }

    func reminder(id: String) async throws -> AppsReminder? {
        try await allowReminders()
        return (store.calendarItem(withIdentifier: id) as? EKReminder).map(Self.read)
    }

    func addReminder(title: String, due: Date?, dueHasTime: Bool, list: String?, notes: String?) async throws -> String {
        try await allowReminders()
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = try calendar(list, for: .reminder)
        if let due {
            let parts: Set<Calendar.Component> = dueHasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            reminder.dueDateComponents = Calendar(identifier: .gregorian).dateComponents(parts, from: due)
            if dueHasTime { reminder.addAlarm(EKAlarm(absoluteDate: due)) }
        }
        try store.save(reminder, commit: true)
        return reminder.calendar?.title ?? "Reminders"
    }

    func completeReminder(id: String) async throws {
        let reminder = try await findReminder(id)
        reminder.isCompleted = true
        try store.save(reminder, commit: true)
    }

    func deleteReminder(id: String) async throws {
        let reminder = try await findReminder(id)
        try store.remove(reminder, commit: true)
    }

    private func findReminder(_ id: String) async throws -> EKReminder {
        try await allowReminders()
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw AppsError("That reminder isn't there. Use an id from reminders.")
        }
        return reminder
    }

    private static func read(_ reminder: EKReminder) -> AppsReminder {
        let parts = reminder.dueDateComponents
        return AppsReminder(
            id: reminder.calendarItemIdentifier, title: reminder.title ?? "Untitled",
            due: parts.flatMap { Calendar(identifier: .gregorian).date(from: $0) }, dueHasTime: parts?.hour != nil,
            list: reminder.calendar?.title ?? "Reminders", notes: reminder.notes ?? "")
    }

    // MARK: - Shared

    /// The named calendar or list, or the usual one. Lists the real names if it isn't there.
    private func calendar(_ name: String?, for type: EKEntityType) throws -> EKCalendar {
        let kind = type == .event ? "calendar" : "list"
        guard let name else {
            let usual = type == .event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
            guard let usual else { throw AppsError("There's no usual \(kind) set up on this Mac.") }
            return usual
        }
        let open = store.calendars(for: type).filter(\.allowsContentModifications)
        if let match = open.first(where: { $0.title.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return match }
        throw AppsError("There's no \(kind) called \(name). There are: \(open.map(\.title).joined(separator: ", ")).")
    }

    private func allowEvents() async throws {
        guard try await store.requestFullAccessToEvents() else {
            throw AppsError("I'm not allowed to see your calendar. Turn on full access for Friday in System Settings, Privacy & Security, Calendars.")
        }
        try Task.checkCancellation()
    }

    private func allowReminders() async throws {
        guard try await store.requestFullAccessToReminders() else {
            throw AppsError("I'm not allowed to see your reminders. Turn on Friday in System Settings, Privacy & Security, Reminders.")
        }
        try Task.checkCancellation()
    }
}
