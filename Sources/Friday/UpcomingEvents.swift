import EventKit
import FridayCore

/// Meetings coming up soon, for reminders. Never asks for calendar access by itself.
enum UpcomingEvents {
    static func nextHour() async -> [RoutineEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let events = try? await CalendarStore().events(from: .now, to: .now + 3600)
        return (events ?? []).map { RoutineEvent(id: $0.id, title: $0.title, start: $0.start, isAllDay: $0.allDay) }
    }
}
