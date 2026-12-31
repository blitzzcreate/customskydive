import Foundation

/// A phrase the user made up, and what they want to happen when they say it.
public struct RoutineCommand: Equatable, Sendable {
    public var phrase: String
    public var steps: String
}

/// Custom commands, in a Markdown file the user can edit: a "## homework mode" heading with the steps under it.
public actor RoutineCommands {
    public static let fileName = "Commands.md"
    static let longestSteps = 600
    static let most = 100
    private static let intro = """
        # Your commands

        Each heading is something you can say to Friday. What Friday should do goes under it.
        """

    private let file: RoutineFile

    init(folder: URL) { file = RoutineFile(folder, Self.fileName) }

    /// Leaves out anything typed into the file that isn't safe to use.
    public func all() throws -> [RoutineCommand] {
        try sections().sections.compactMap { section in
            try? Self.check(phrase: section.title, steps: section.lines.joined(separator: " "))
        }
    }

    /// Adds a command, or changes the steps of one that's already there. True when it changed one.
    @discardableResult
    func save(phrase: String, steps: String) throws -> Bool {
        let command = try Self.check(phrase: phrase, steps: steps)
        var page = try sections()
        if page.sections.isEmpty, page.intro.allSatisfy(\.isEmpty) { page.intro = [Self.intro] }
        let index = page.sections.firstIndex { Self.key($0.title) == Self.key(command.phrase) }
        if let index {
            page.sections[index].lines = [command.steps]
        } else {
            guard page.sections.count < Self.most else { throw RoutineError("You already have \(Self.most) commands. Delete one first.") }
            page.sections.append(.init(title: command.phrase, lines: [command.steps]))
        }
        try file.write(page.text)
        return index != nil
    }

    func delete(_ phrase: String) throws -> String {
        var page = try sections()
        guard let match = Self.match(phrase, in: page.sections.map(\.title)),
            let index = page.sections.firstIndex(where: { $0.title == match })
        else { throw RoutineError("I don't have a command called “\(RoutineText.oneLine(phrase))”.") }
        page.sections.remove(at: index)
        try file.write(page.text)
        return match
    }

    /// The command the user just said, if that's all they said.
    public func matching(_ text: String) -> RoutineCommand? {
        guard let commands = try? all(), let phrase = Self.match(text, in: commands.map(\.phrase)) else { return nil }
        return commands.first { $0.phrase == phrase }
    }

    private func sections() throws -> RoutineSections { RoutineSections(try file.read() ?? "") }

    // MARK: - Rules

    static func check(phrase: String, steps: String) throws -> RoutineCommand {
        let phrase = RoutineText.oneLine(phrase).trimmingCharacters(in: CharacterSet(charactersIn: "#\"“”'.,!? "))
        let steps = RoutineText.oneLine(steps)
        let words = Self.words(phrase)
        guard words.joined().count >= 4, words.count <= 8, phrase.count <= 60 else {
            throw RoutineError("Pick a phrase of one to eight words, at least four letters long.")
        }
        // These already mean something, and "yes" could answer a question about something risky.
        guard !Phrase.isDismissal(phrase), RoutineTrigger.match(phrase) == nil, !answers.contains(words.joined(separator: " ")) else {
            throw RoutineError("“\(phrase)” already means something to me. Pick another phrase.")
        }
        guard steps.contains(where: \.isLetter) else { throw RoutineError("What should “\(phrase)” do?") }
        guard steps.count <= longestSteps else { throw RoutineError("That's too long. Keep the steps under \(longestSteps) characters.") }
        if let problem = MemoryFilter.problem(in: phrase) ?? MemoryFilter.problem(in: steps), problem != .health {
            throw RoutineError(problem.explanation)
        }
        return RoutineCommand(phrase: phrase, steps: steps)
    }

    private static let answers: Set<String> = [
        "yeah", "yes do it", "yes please", "do it", "go ahead", "sure thing", "sounds good", "go for it", "confirm", "approve",
        "approved", "not now", "no thanks", "send it", "that's right", "correct", "absolutely",
    ]
    private static let filler: Set<String> = ["ok", "okay", "hey", "friday", "please", "um", "uh", "alright", "now"]

    private static func words(_ text: String) -> [String] {
        var words = Phrase.words(in: text)[...]
        while let first = words.first, filler.contains(first) { words.removeFirst() }
        while let last = words.last, filler.contains(last) { words.removeLast() }
        return Array(words)
    }

    private static func key(_ text: String) -> String { words(text).joined().filter { $0 != "'" } }

    /// The whole sentence has to be the phrase, give or take a letter or two of misheard spelling.
    static func match(_ text: String, in phrases: [String]) -> String? {
        let said = key(text)
        guard !said.isEmpty, said.count <= 80 else { return nil }
        if let exact = phrases.first(where: { key($0) == said }) { return exact }
        let close = phrases.filter { phrase in
            let phrase = key(phrase)
            let slack = min(2, phrase.count / 7)
            // "Mode 1" and "mode 2" are different commands.
            guard slack > 0, abs(phrase.count - said.count) <= slack, phrase.filter(\.isNumber) == said.filter(\.isNumber) else { return false }
            return distance(Array(phrase), Array(said)) <= slack
        }
        return close.count == 1 ? close[0] : nil
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in a.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (a[i] == b[j] ? 0 : 1))
                diagonal = above
            }
        }
        return row[b.count]
    }
}

/// Things you can say that start one of Friday's own routines.
public enum RoutineTrigger: Equatable, Sendable {
    case morning, evening, greeting

    private static let evenings: Set<String> = [
        "good night", "goodnight", "night night", "nighty night", "have a good night", "end of day", "end my day", "wrap up my day",
        "wrap up the day", "let's wrap up the day", "call it a night", "let's call it a night", "i'm calling it a night",
        "call it a day", "let's call it a day", "i'm calling it a day", "i'm going to bed", "i'm off to bed", "i'm heading to bed",
        "i'm going to sleep", "time for bed",
    ]
    private static let mornings: Set<String> = [
        "morning briefing", "my morning briefing", "give me my morning briefing", "give me the morning briefing", "my briefing",
        "give me my briefing", "give me the briefing", "brief me", "start my morning briefing", "start my day",
    ]
    private static let filler: Set<String> = ["ok", "okay", "hey", "friday", "please", "now", "alright", "well", "um", "uh", "thanks", "thank", "you", "then", "i", "think"]

    /// Only when that's the whole sentence.
    static func match(_ text: String) -> RoutineTrigger? {
        let words = Phrase.words(in: text)
        for core in [words, words.filter { !filler.contains($0) }] {
            let core = core.joined(separator: " ")
            if evenings.contains(core) { return .evening }
            if mornings.contains(core) { return .morning }
            if core == "good morning" || core == "morning" { return .greeting }
        }
        return nil
    }
}
