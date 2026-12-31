import Foundation

/// Choices and small facts the routines need between launches.
public struct RoutineSettings: Codable, Equatable, Sendable {
    public var homeCity: String?
    /// Extra detail for the news, such as teams to follow.
    public var newsTopics: [String]?
    public var briefingOn = true
    /// The first hour the morning briefing can start by itself, and the hour it no longer will.
    public var briefingFrom = 5
    public var briefingUntil = 12
    public var suggestionsOn = true

    /// The home router. Never sent to Claude.
    var homeNetwork: String?
    var lastBriefing: String?
    var briefingTries = 0
    var briefingFailed = false
    var askedForDetails = false
    var explainedFocusSetup = false
    /// End of day turned dark mode on, so it can be undone.
    var turnedDark = false

    public init() {}

    public init(from decoder: Decoder) throws {
        // Missing or odd values fall back to the defaults, so an older file still works.
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func get<Value: Decodable>(_ key: CodingKeys, _ fallback: Value) -> Value { (try? values.decode(Value.self, forKey: key)) ?? fallback }
        homeCity = try? values.decode(String.self, forKey: .homeCity)
        newsTopics = try? values.decode([String].self, forKey: .newsTopics)
        briefingOn = get(.briefingOn, true)
        briefingFrom = get(.briefingFrom, 5)
        briefingUntil = get(.briefingUntil, 12)
        suggestionsOn = get(.suggestionsOn, true)
        homeNetwork = try? values.decode(String.self, forKey: .homeNetwork)
        lastBriefing = try? values.decode(String.self, forKey: .lastBriefing)
        briefingTries = get(.briefingTries, 0)
        briefingFailed = get(.briefingFailed, false)
        askedForDetails = get(.askedForDetails, false)
        explainedFocusSetup = get(.explainedFocusSetup, false)
        turnedDark = get(.turnedDark, false)
    }
}

actor RoutineSettingsStore {
    private let file: RoutineFile
    init(folder: URL) { file = RoutineFile(folder, "routines.json") }

    func get() -> RoutineSettings { (try? file.load(RoutineSettings.self)) ?? RoutineSettings() }

    @discardableResult
    func change<Result: Sendable>(_ body: @Sendable (inout RoutineSettings) throws -> Result) throws -> Result {
        var settings = try file.load(RoutineSettings.self) ?? RoutineSettings()
        let result = try body(&settings)
        try file.save(settings)
        return result
    }
}

enum RoutineDay {
    /// Days turn over at 4 am, so a late night still counts as the same day.
    static let turnover: TimeInterval = 4 * 3600

    static func key(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date.addingTimeInterval(-turnover))
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
