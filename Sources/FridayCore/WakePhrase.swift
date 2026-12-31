import Foundation

/// What a few words overheard by the wake listener mean.
public enum WakeMatch: Equatable, Sendable {
    case none
    /// "Okay Friday", with whatever was said after it.
    case wake(rest: String)
    case goodNight
    /// "Okay Friday, that's good" and the like.
    case stop
}

/// Finds "Okay Friday" or "Hey Friday" in what the recognizer wrote, allowing for how it mishears.
///
/// "Okay Friday" is also an ordinary answer to "which day?". The first words after it decide. Openings
/// that no request starts with ("works for me", "sounds good") never count. Openings that could go either
/// way ("at five", "is the deadline") count only if the punctuation says Friday is a name. Anything else
/// counts, because repeating yourself is more annoying than an extra chime.
public enum WakePhrase {
    struct Token: Equatable {
        var word: String
        /// As written, and the punctuation and spaces after it.
        var original: String
        var gap = ""
        var pause: Pause = .none
    }

    enum Pause { case none, comma, sentence }

    /// - Parameters:
    ///   - lenient: The audio began in the middle of other talk, so "Okay" may not be the first word.
    ///   - spoken: What Friday has been saying aloud, which the microphone hears too.
    public static func match(_ text: String, lenient: Bool = false, spoken: [String] = []) -> WakeMatch {
        var heard = tokens(in: text)
        var echo: Set<String> = []
        if !spoken.isEmpty {
            let said = spoken.map { tokens(in: $0).map(\.word) }
            echo = Set(said.joined())
            heard = removingEcho(from: heard, spoken: said)
        }
        for start in starts(in: heard, anywhere: lenient || !spoken.isEmpty) {
            let found = match(heard[start...], echo: echo)
            if found != .none { return found }
        }
        // "That's enough, Friday"
        if heard.contains(where: { $0.word == "friday" }), Phrase.isDismissal(join(heard[...])) { return .stop }
        return .none
    }

    static func wordCount(_ text: String) -> Int { tokens(in: text).count }

    // MARK: - Words

    private static let okay: Set<String> = ["okay", "ok", "okey", "kay", "'kay", "k'ay", "hokay", "oké"]
    private static let friday: Set<String> = ["friday", "fryday", "frieday", "fri'day"]

    static func tokens(in text: String) -> [Token] {
        var raw: [Token] = []
        var word = ""
        func close() {
            if word.contains(where: { $0.isLetter || $0.isNumber }) { raw.append(Token(word: word.lowercased(), original: word)) }
            word = ""
        }
        for character in text.replacingOccurrences(of: "’", with: "'") {
            if character.isLetter || character.isNumber || character == "'" {
                word.append(character)
                continue
            }
            close()
            guard !raw.isEmpty else { continue }
            raw[raw.count - 1].gap.append(character)
            if ".!?…".contains(character) {
                raw[raw.count - 1].pause = .sentence
            } else if ",;:—–".contains(character), raw[raw.count - 1].pause == .none {
                raw[raw.count - 1].pause = .comma
            }
        }
        close()

        var result: [Token] = []
        var index = 0
        while index < raw.count {
            var token = raw[index]
            if index + 1 < raw.count, let joined = joined(token.word, raw[index + 1].word) {
                let second = raw[index + 1]
                token = Token(word: joined, original: token.original + token.gap + second.original, gap: second.gap, pause: second.pause)
                index += 1
            } else if okay.contains(token.word) {
                token.word = "okay"
            } else if friday.contains(token.word) {
                token.word = "friday"
            } else if ["goodnight", "goodnite"].contains(token.word) {
                token.word = "goodnight"
            }
            result.append(token)
            index += 1
        }
        return result
    }

    /// Words the recognizer sometimes splits in two.
    private static func joined(_ first: String, _ second: String) -> String? {
        switch (first, second) {
        case ("o", "k"), ("o", "kay"), ("oh", "kay"): "okay"
        case ("fri", "day"), ("fry", "day"), ("fried", "day"), ("frie", "day"): "friday"
        case ("good", "night"), ("good", "nite"), ("good", "knight"): "goodnight"
        default: nil
        }
    }

    private static func join(_ tokens: ArraySlice<Token>) -> String {
        tokens.map { $0.original + $0.gap }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Where a phrase may begin

    private static let openers: Set<String> = ["um", "uh", "oh", "ah", "hey", "hi", "well", "so", "alright", "right", "and", "okay"]
    /// "Is it okay Friday?" and "that's okay, Friday's fine" aren't calling anyone.
    private static let beforeAnAdjective: Set<String> = [
        "is", "it", "it's", "its", "that", "that's", "be", "was", "are", "am", "i'm", "you", "you're", "we're", "they're", "he's",
        "she's", "if", "seem", "seems", "look", "looks", "sound", "sounds", "feel", "feeling", "not", "an", "the", "totally",
        "perfectly", "just", "being", "been", "said", "says", "say",
    ]

    private static func starts(in tokens: [Token], anywhere: Bool) -> [Int] {
        var result: [Int] = []
        for index in tokens.indices {
            let atStart = tokens[..<index].allSatisfy { openers.contains($0.word) } || tokens[index - 1].pause == .sentence
            if atStart || (anywhere && !beforeAnAdjective.contains(tokens[index - 1].word)) { result.append(index) }
        }
        return result
    }

    // MARK: - What it means

    private static let goodNightEndings: Set<String> = [
        "please", "thanks", "thank", "you", "see", "tomorrow", "sleep", "well", "and", "in", "the", "morning", "now", "bye", "everything", "for",
    ]

    private static func match(_ tokens: ArraySlice<Token>, echo: Set<String>) -> WakeMatch {
        let words = tokens.map(\.word)
        func isGoodNight(_ rest: ArraySlice<String>) -> Bool {
            rest.count <= 6 && rest.allSatisfy { goodNightEndings.contains($0) || echo.contains($0) }
        }
        if words.starts(with: ["goodnight", "friday"]) { return isGoodNight(words[2...]) ? .goodNight : .none }
        // "Hey Friday" works just as well, because people say it out of habit.
        guard let first = words.first, ["okay", "hey", "hay"].contains(first), words.dropFirst().first == "friday" else { return .none }

        let rest = tokens.dropFirst(2)
        let next = Array(words.dropFirst(2))
        if next.first == "goodnight", isGoodNight(next[1...]) { return .goodNight }
        if next.allSatisfy(["please", "um", "uh", "er", "hmm"].contains) { return .wake(rest: "") }
        if Phrase.isDismissal(join(rest)) { return .stop }
        if !echo.isEmpty {
            // Friday was still talking, so a few of its own words may trail behind.
            for length in stride(from: min(rest.count - 1, 6), to: 0, by: -1)
            where Phrase.isDismissal(join(rest.prefix(length))) && next[length...].allSatisfy(echo.contains) { return .stop }
        }
        let okayPause = tokens.first!.pause, fridayPause = tokens.dropFirst().first!.pause
        if isAboutTheDay(next, named: fridayPause != .none, answer: okayPause != .none && fridayPause == .none) { return .none }
        return .wake(rest: join(rest))
    }

    private static let neverRequests: Set<String> = ["works", "work", "sounds", "seems", "suits", "it'll"]
    private static let neverRequestPairs: Set<String> = [
        "that works", "that sounds", "that should", "that would", "it works", "it sounds", "see you", "we'll see", "looks good", "looks fine",
        "looks like", "looks great", "next week", "next month",
    ]
    private static let agreement: Set<String> = [
        "good", "great", "perfect", "fine", "cool", "sure", "then", "yeah", "yes", "yep", "deal", "nice", "it", "is", "awesome", "okay", "right",
    ]
    private static let couldBeADate: Set<String> = [
        "at", "night", "nights", "morning", "mornings", "afternoon", "afternoons", "evening", "evenings", "the", "or", "and", "then", "after",
        "before", "in", "for", "around", "by", "from", "until", "to", "with", "afterwards", "it", "noon", "midnight", "lunch",
        "dinner", "because", "but", "since", "if", "as", "might", "may", "of", "on", "not", "maybe", "too",
    ]
    private static let helpers: Set<String> = ["is", "was", "will", "would", "can", "could", "should", "does", "did", "has", "might"]
    private static let describesTheDay: Set<String> = [
        "fine", "good", "great", "ok", "okay", "perfect", "best", "better", "work", "be", "when", "not", "also", "still", "probably", "definitely",
        "out", "off", "free", "busy", "too", "just", "really", "always", "usually", "actually",
    ]

    /// - Parameters:
    ///   - named: There's a pause after "Friday", as there is after a name.
    ///   - answer: Written "Okay, Friday is…", so Friday reads as the day.
    private static func isAboutTheDay(_ next: [String], named: Bool, answer: Bool) -> Bool {
        guard let first = next.first else { return false }
        if neverRequests.contains(first) || agreement.isSuperset(of: next) { return true }
        guard next.count > 1 else { return couldBeADate.contains(first) && !named }
        if neverRequestPairs.contains("\(first) \(next[1])") { return true }
        if helpers.contains(first) {
            return describesTheDay.contains(next[1]) || (answer && ["the", "my", "a", "our", "your"].contains(next[1]))
        }
        return couldBeADate.contains(first) && !named
    }

    // MARK: - Friday's own voice

    /// Drops runs of words that match what Friday is saying. Short runs stay, since you may well use the
    /// same words, unless they include "okay" or "Friday", which is what would set it off.
    private static func removingEcho(from heard: [Token], spoken: [[String]]) -> [Token] {
        var result: [Token] = []
        var index = 0
        while index < heard.count {
            var longest = 0
            for sentence in spoken {
                for start in sentence.indices {
                    var length = 0
                    while index + length < heard.count, start + length < sentence.count,
                        heard[index + length].word == sentence[start + length]
                    { length += 1 }
                    longest = max(longest, length)
                }
            }
            let run = heard[index..<(index + longest)].map(\.word)
            let name = run.firstIndex(of: "friday")
            if longest >= 3 || (name.map { $0 > 0 } ?? false) {
                index += longest
            } else {
                result.append(heard[index])
                index += 1
            }
        }
        return result
    }
}
