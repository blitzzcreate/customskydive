import Foundation

/// Lengths of time the way people say them: "25 minutes", "an hour and a half", "1h 30m".
public enum TimerDuration {
    static let longest: TimeInterval = 7 * 86_400

    private static let units: [String: Double] = [
        "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1, "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
        "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "day": 86_400, "days": 86_400,
    ]
    private static let numbers: [String: Double] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90, "couple": 2, "hundred": 100,
    ]
    private static let ignored: Set<String> = ["and", "of", "for", "about", "in"]

    /// Nil when it isn't clearly a length of time between a second and a week.
    public static func parse(_ text: String) -> TimeInterval? {
        let spaced = text.lowercased()
            .replacingOccurrences(of: #"(\d)([a-z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"([a-z])(\d)"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"[-,]|\.(?!\d)"#, with: " ", options: .regularExpression)
        let tokens = spaced.split(whereSeparator: \.isWhitespace).map(String.init)
        var total = 0.0, amount: Double?, lastUnit: Double?

        for (index, token) in tokens.enumerated() {
            let next = index + 1 < tokens.count ? tokens[index + 1] : ""
            if let unit = units[token] {
                guard let count = amount else { return nil }
                total += count * unit
                amount = nil
                lastUnit = unit
            } else if let part = ["half": 0.5, "quarter": 0.25, "quarters": 0.25][token] {
                if let count = amount {
                    // "Two and a half", but "three quarters".
                    amount = token == "half" || tokens[index - 1] != Self.name(of: count) ? count + part : count * part
                } else if let lastUnit, units[next] == nil, !["a", "an", "of"].contains(next) {
                    total += part * lastUnit
                } else {
                    amount = part
                }
            } else if token == "a" || token == "an" {
                if amount == nil, units[next] != nil { amount = 1 }
            } else if token == "hundred" {
                amount = (amount ?? 1) * 100
            } else if let number = numbers[token] {
                if let tens = amount {
                    guard tens >= 100 && tens.truncatingRemainder(dividingBy: 100) == 0 && number < 100
                        || number < 10 && tens >= 20 && tens.truncatingRemainder(dividingBy: 10) == 0
                    else { return nil }
                    amount = tens + number
                } else { amount = number }
            } else if let number = Double(token), number >= 0, number.isFinite {
                guard amount == nil else { return nil }
                amount = number
            } else if !ignored.contains(token) {
                return nil
            }
        }
        if let amount {
            // "An hour thirty"
            guard lastUnit == 3600 else { return nil }
            total += amount * 60
        }
        return total >= 1 && total <= longest ? total.rounded() : nil
    }

    private static func name(of number: Double) -> String? {
        numbers.first { $0.value == number && $0.key != "couple" }?.key
    }

    /// "1 hour and 30 minutes"
    public static func spoken(_ seconds: TimeInterval) -> String {
        RoutineText.list(parts(seconds).map { "\($0.count) \($0.unit)\($0.count == 1 ? "" : "s")" })
    }

    /// "Your 25 minutes are up" or "Your hour is up"
    static func up(_ seconds: TimeInterval, late: Bool = false) -> String {
        let parts = parts(seconds)
        if parts.count == 1, parts[0].count == 1 { return "Your \(parts[0].unit) \(late ? "was" : "is") up" }
        return "Your \(spoken(seconds)) \(late ? "were" : "are") up"
    }

    private static func parts(_ seconds: TimeInterval) -> [(count: Int, unit: String)] {
        let whole = max(1, Int(seconds.rounded()))
        let all = [
            (whole / 86_400, "day"), (whole % 86_400 / 3600, "hour"), (whole % 3600 / 60, "minute"), (whole % 60, "second"),
        ]
        return all.filter { $0.0 > 0 }.map { (count: $0.0, unit: $0.1) }
    }

    /// The next time a clock shows this: "7:30 am", "19:30", "noon", "tomorrow at 6 am", "2027-01-02 07:30".
    static func clockTime(_ text: String, now: Date, calendar: Calendar) -> Date? {
        var text = text.lowercased().replacingOccurrences(of: "a.m.", with: "am").replacingOccurrences(of: "p.m.", with: "pm")
            // "2027-01-02T07:30" and "2027-01-02 07:30" both work.
            .replacingOccurrences(of: #"(\d)t(\d)"#, with: "$1 $2", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var day: DateComponents?
        if let range = text.range(of: #"^\d{4}-\d{2}-\d{2}\s+"#, options: .regularExpression) {
            let parts = text[range].split { !$0.isNumber }.compactMap { Int($0) }
            day = DateComponents(year: parts[0], month: parts[1], day: parts[2])
            text = String(text[range.upperBound...])
        }
        var words = text.split(separator: " ").map(String.init).filter { !["at", "the", "in", "morning", "this"].contains($0) }
        var tomorrow = false, today = false
        words.removeAll { word in
            if word == "tomorrow" { tomorrow = true }
            if word == "today" { today = true }
            return word == "tomorrow" || word == "today"
        }
        let time = words.joined()
        var hour: Int, minute = 0
        if time == "noon" { hour = 12 } else if time == "midnight" { hour = 0 } else {
            guard time.range(of: #"^\d{1,2}((:\d{2})(:00)?(am|pm)?|(am|pm))$"#, options: .regularExpression) != nil else { return nil }
            let digits = time.split { !$0.isNumber }.compactMap { Int($0) }
            hour = digits[0]
            minute = digits.count > 1 ? digits[1] : 0
            if time.hasSuffix("m") {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (time.hasSuffix("pm") ? 12 : 0)
            }
        }
        guard hour < 24, minute < 60 else { return nil }
        let clock = DateComponents(hour: hour, minute: minute, second: 0)
        if var day {
            day.hour = hour
            day.minute = minute
            guard let date = calendar.date(from: day), calendar.component(.day, from: date) == day.day, date > now else { return nil }
            return date
        }
        // From just before midnight, so midnight itself counts as part of the day.
        let start = tomorrow ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!.addingTimeInterval(-1) : now
        guard let date = calendar.nextDate(after: start, matching: clock, matchingPolicy: .nextTime) else { return nil }
        return today && !calendar.isDate(date, inSameDayAs: now) ? nil : date
    }
}
