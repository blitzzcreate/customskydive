import Foundation

/// Reads the dates Claude sends, such as 2026-12-31 or 2026-12-31T15:00, and says them out loud.
struct AppsDate: Equatable, Sendable {
    var date: Date
    var hasTime: Bool

    init(date: Date, hasTime: Bool) {
        self.date = date
        self.hasTime = hasTime
    }

    /// Local time unless the text has its own offset. Returns nil for impossible dates.
    init?(_ text: String?, timeZone: TimeZone = .current) {
        let pattern = #"^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ](\d{1,2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}:?\d{2})?)?$"#
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            let expression = try? NSRegularExpression(pattern: pattern),
            let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        func part(_ index: Int) -> String? { Range(match.range(at: index), in: text).map { String(text[$0]) } }
        func number(_ index: Int) -> Int { part(index).flatMap { Int($0) } ?? 0 }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if let offset = part(7) {
            let digits = offset.filter(\.isNumber)
            let minutes = (Int(digits.prefix(2)) ?? 0) * 60 + (Int(digits.suffix(2)) ?? 0)
            guard let zone = TimeZone(secondsFromGMT: (offset.hasPrefix("-") ? -60 : 60) * minutes) else { return nil }
            calendar.timeZone = zone
        }
        guard number(4) < 24, number(5) < 60, number(6) < 60,
            let date = calendar.date(
                from: DateComponents(
                    year: number(1), month: number(2), day: number(3), hour: number(4), minute: number(5), second: number(6))),
            calendar.component(.day, from: date) == number(3), calendar.component(.month, from: date) == number(2)
        else { return nil }
        self.init(date: date, hasTime: part(4) != nil)
    }

    /// The start of the day after this one. A range that ends on a plain date includes that day.
    func endOfRange(timeZone: TimeZone = .current) -> Date {
        guard !hasTime else { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(byAdding: .day, value: 1, to: date) ?? date
    }

    /// "Thursday 31 December at 3:00 PM". Adds the year when it isn't this year or soon.
    func spoken(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let far = abs(date.timeIntervalSince(now)) > 180 * 86_400
        return Self.format(date, "EEEE d MMMM\(far ? " yyyy" : "")", timeZone) + (hasTime ? " at " + time(timeZone: timeZone) : "")
    }

    func time(timeZone: TimeZone = .current) -> String { Self.format(date, "h:mm a", timeZone) }

    static func format(_ date: Date, _ format: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
