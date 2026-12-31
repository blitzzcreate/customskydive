import Foundation

public struct AppsEvent: Equatable, Sendable {
    public var id: String, title: String, start: Date, end: Date, allDay: Bool, calendar: String, location: String, notes: String
    /// How many other people are invited.
    public var invited: Int
    public var repeats: Bool
    public init(
        id: String, title: String, start: Date, end: Date, allDay: Bool = false, calendar: String, location: String = "",
        notes: String = "", invited: Int = 0, repeats: Bool = false
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.location = location
        self.notes = notes
        self.invited = invited
        self.repeats = repeats
    }

    /// Every date of a repeating event shares one identifier, so ids carry the start time as well.
    public static func id(_ identifier: String, start: Date) -> String { "\(Int(start.timeIntervalSince1970))/\(identifier)" }
    public static func parts(of id: String) -> (identifier: String, start: Date)? {
        guard let slash = id.firstIndex(of: "/"), let seconds = Double(id[..<slash]) else { return nil }
        let identifier = String(id[id.index(after: slash)...])
        return identifier.isEmpty ? nil : (identifier, Date(timeIntervalSince1970: seconds))
    }
}

public struct AppsNewEvent: Equatable, Sendable {
    public var title: String, start: Date, end: Date, allDay: Bool
    public var calendar: String?
    public var location: String?
    public var notes: String?
    public var alertMinutes: Int?
    /// daily, weekly, monthly or yearly.
    public var repeats: String?
}

public struct AppsReminder: Equatable, Sendable {
    public var id: String, title: String
    public var due: Date?
    public var dueHasTime: Bool, list: String, notes: String
    public init(id: String, title: String, due: Date? = nil, dueHasTime: Bool = false, list: String, notes: String = "") {
        self.id = id
        self.title = title
        self.due = due
        self.dueHasTime = dueHasTime
        self.list = list
        self.notes = notes
    }
}

/// The Mac's calendars and reminders. The app uses EventKit, and tests use a pretend one.
public protocol AppsCalendarStore: Sendable {
    func events(from: Date, to: Date) async throws -> [AppsEvent]
    func event(id: String) async throws -> AppsEvent?
    /// Returns the name of the calendar it went in.
    func add(_ event: AppsNewEvent) async throws -> String
    func deleteEvent(id: String, andLater: Bool) async throws
    /// Unfinished ones only.
    func reminders() async throws -> [AppsReminder]
    func reminder(id: String) async throws -> AppsReminder?
    func addReminder(title: String, due: Date?, dueHasTime: Bool, list: String?, notes: String?) async throws -> String
    func completeReminder(id: String) async throws
    func deleteReminder(id: String) async throws
}

/// Tools for Apple's Calendar and Reminders, including any accounts added to them.
public enum AppsCalendar {
    static func line(_ event: AppsEvent, timeZone: TimeZone = .current) -> String {
        let start = AppsDate(date: event.start, hasTime: !event.allDay), end = AppsDate(date: event.end, hasTime: true)
        var text = "[\(event.id)] \(AppsText.quoted(event.title, limit: 120)): \(start.spoken(timeZone: timeZone))"
        // All-day events end a moment before midnight, or at midnight the next day.
        if event.allDay {
            let last = AppsDate(date: max(event.start, event.end.addingTimeInterval(-1)), hasTime: false).spoken(timeZone: timeZone)
            text += last == start.spoken(timeZone: timeZone) ? ", all day" : " to \(last), all day"
        } else {
            let sameDay = AppsDate.format(event.start, "yyyyMMdd", timeZone) == AppsDate.format(event.end, "yyyyMMdd", timeZone)
            text += " to " + (sameDay ? end.time(timeZone: timeZone) : end.spoken(timeZone: timeZone))
        }
        if !event.location.isEmpty { text += ", at \(AppsText.gist(event.location, limit: 80))" }
        if event.invited > 0 { text += ", with \(AppsText.count(event.invited, "other person", plural: "other people"))" }
        if event.repeats { text += ", repeats" }
        text += ", in \(event.calendar)"
        return event.notes.isEmpty ? text : text + ". Notes: \(AppsText.gist(event.notes, limit: 200))"
    }

    static func newEvent(_ input: JSON, timeZone: TimeZone = .current) throws -> AppsNewEvent {
        guard let title = input.text("title") else { throw AppsError("The event needs a title.") }
        guard let start = AppsDate(input["start"].string, timeZone: timeZone) else { throw AppsError("The start has to look like 2026-12-31T15:00, or 2026-12-31 for all day.") }
        var end = start.hasTime ? start.date.addingTimeInterval(3600) : start.date
        if let text = input.text("end") {
            guard let given = AppsDate(text, timeZone: timeZone), given.hasTime == start.hasTime else { throw AppsError("The end has to be written the same way as the start.") }
            end = given.date
        }
        guard end >= start.date else { throw AppsError("The end is before the start.") }
        return AppsNewEvent(
            title: title, start: start.date, end: end, allDay: !start.hasTime, calendar: input.text("calendar"), location: input.text("location"),
            notes: input.text("notes"), alertMinutes: input["alert_minutes"].int.map { max(0, $0) }, repeats: input.text("repeats"))
    }

    public static func tools(_ store: AppsCalendarStore) -> [Tool] {
        let dateHelp = "Local time, like 2026-12-31T15:00."
        return [
            Tool(
                "calendar_events", "Lists events in the Mac's Calendar app between two dates, with ids for calendar_delete.",
                properties: [
                    "from": .field("string", "Like 2026-12-31 or 2026-12-31T15:00."), "to": .field("string", "Same format. A plain date includes that whole day."),
                ], required: ["from", "to"]
            ) { input in
                guard let from = AppsDate(input["from"].string), let to = AppsDate(input["to"].string) else { return .error("Dates have to look like 2026-12-31 or 2026-12-31T15:00.") }
                let end = to.endOfRange()
                guard end > from.date, end.timeIntervalSince(from.date) <= 370 * 86_400 else { return .error("Pick a range of up to a year, with the earlier date first.") }
                let events = try await store.events(from: from.date, to: end).sorted { $0.start < $1.start }
                guard !events.isEmpty else { return .text("Nothing on the calendar then.") }
                let more = events.count > 100 ? "\nAnd \(events.count - 100) more. Ask for a shorter range to see them." : ""
                return .text(AppsText.outside + "\n" + events.prefix(100).map { line($0) }.joined(separator: "\n") + more)
            },
            Tool(
                "calendar_add", "Adds an event to the Mac's Calendar app, just for the user. It can't invite people; for that, use a calendar connector.",
                properties: [
                    "title": .field("string", "The title."), "start": .field("string", dateHelp + " A plain date makes it all day."),
                    "end": .field("string", "Same format as the start. For all day, the last day. Leave out for one hour or one day."),
                    "location": .field("string", "Where."), "notes": .field("string", "Extra details."),
                    "calendar": .field("string", "An existing calendar's name. Leave out for the usual one."),
                    "alert_minutes": .field("integer", "Alert this many minutes before."),
                    "repeats": .choice(["daily", "weekly", "monthly", "yearly"], "Leave out if it happens once."),
                ], required: ["title", "start"]
            ) { input in
                let event = try newEvent(input)
                let calendar = try await store.add(event)
                return .text("Added \(AppsText.quoted(event.title, limit: 120)) for \(AppsDate(date: event.start, hasTime: !event.allDay).spoken()) to the \(calendar) calendar.")
            },
            .planned(
                "calendar_delete", "Deletes an event from the Mac's Calendar app. Friday asks the user first.",
                properties: [
                    "id": .field("string", "The id from calendar_events."),
                    "and_later": .field("boolean", "For a repeating event, also delete every later one. Usually false."),
                ], required: ["id"]
            ) { input in
                let id = input["id"].string ?? ""
                guard let event = try await store.event(id: id) else { throw AppsError("that event isn't on the calendar. Use an id from calendar_events.") }
                let later = event.repeats && input["and_later"].bool == true
                let when = AppsDate(date: event.start, hasTime: !event.allDay).spoken()
                let told = event.invited > 0 ? " \(AppsText.count(event.invited, "other person is", plural: "other people are")) invited and may be told." : ""
                return AppsPlan(risk: .touchID("Delete \(AppsText.quoted(event.title, limit: 100)) on \(when)\(later ? ", and every later one" : "")?\(told)")) {
                    try await store.deleteEvent(id: id, andLater: later)
                    return .text("Deleted.")
                }
            },
            Tool(
                "reminders", "Lists unfinished reminders in the Mac's Reminders app, with ids for reminder_complete and reminder_delete. The soonest come first.",
                properties: [
                    "due_by": .field("string", "Only ones due by then, including overdue ones. Like 2026-12-31."), "list": .field("string", "Only this list."),
                ]
            ) { input in
                var cutoff: Date?
                if let text = input.text("due_by") {
                    guard let date = AppsDate(text) else { return .error("The date has to look like 2026-12-31.") }
                    cutoff = date.endOfRange()
                }
                let list = input.text("list").map(AppsText.folded)
                let found = try await store.reminders().filter { reminder in
                    (list == nil || AppsText.folded(reminder.list) == list) && (cutoff.map { cutoff in reminder.due.map { $0 < cutoff } ?? false } ?? true)
                }.sorted { ($0.due ?? .distantFuture, $0.title) < ($1.due ?? .distantFuture, $1.title) }
                guard !found.isEmpty else { return .text("No reminders.") }
                let lines = found.prefix(100).map { reminder in
                    let due = reminder.due.map { ", due " + AppsDate(date: $0, hasTime: reminder.dueHasTime).spoken() } ?? ""
                    return "[\(reminder.id)] \(AppsText.quoted(reminder.title))\(due), in \(reminder.list)" + (reminder.notes.isEmpty ? "" : ". Notes: \(AppsText.gist(reminder.notes, limit: 200))")
                }
                return .text(lines.joined(separator: "\n") + (found.count > 100 ? "\nAnd \(found.count - 100) more." : ""))
            },
            Tool(
                "reminder_add", "Adds a reminder to the Mac's Reminders app. With a time, it alerts then, on the user's phone too.",
                properties: [
                    "title": .field("string", "What to remember."), "due": .field("string", dateHelp + " A plain date has no alert time."),
                    "list": .field("string", "An existing list's name. Leave out for the usual one."), "notes": .field("string", "Extra details."),
                ], required: ["title"]
            ) { input in
                guard let title = input.text("title") else { return .error("The reminder needs a title.") }
                let due = AppsDate(input["due"].string)
                if due == nil, input.text("due") != nil { return .error("The due date has to look like 2026-12-31 or 2026-12-31T15:00.") }
                let list = try await store.addReminder(title: title, due: due?.date, dueHasTime: due?.hasTime ?? false, list: input.text("list"), notes: input.text("notes"))
                return .text("Added \(AppsText.quoted(title)) to \(list)\(due.map { ", due " + $0.spoken() } ?? "").")
            },
            Tool(
                "reminder_complete", "Ticks off a reminder.", properties: ["id": .field("string", "The id from reminders.")], required: ["id"]
            ) { input in
                try await store.completeReminder(id: input["id"].string ?? "")
                return .text("Ticked off.")
            },
            .planned(
                "reminder_delete", "Deletes a reminder. Friday asks the user first. If it's simply done, use reminder_complete.",
                properties: ["id": .field("string", "The id from reminders.")], required: ["id"]
            ) { input in
                let id = input["id"].string ?? ""
                guard let reminder = try await store.reminder(id: id) else { throw AppsError("that reminder isn't there. Use an id from reminders.") }
                return AppsPlan(risk: .touchID("Delete the reminder \(AppsText.quoted(reminder.title, limit: 100)) from \(reminder.list)?")) {
                    try await store.deleteReminder(id: id)
                    return .text("Deleted.")
                }
            },
        ]
    }
}
