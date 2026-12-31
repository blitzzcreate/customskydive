import Foundation

/// Cuts Claude's reply into sentences as it arrives, so Friday can start talking
/// before the whole answer is finished.
public struct SentenceChunker: Sendable {
    private var buffer = ""
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "etc", "e.g", "i.e", "approx", "no", "inc", "u.s", "u.k",
    ]

    public init() {}

    public mutating func feed(_ text: String) -> [String] {
        buffer += text
        var sentences: [String] = []
        while let end = nextBoundary() {
            append(String(buffer[..<end]), to: &sentences)
            buffer = String(buffer[end...])
        }
        return sentences
    }

    /// Whatever is left once the reply is complete.
    public mutating func flush() -> [String] {
        var sentences: [String] = []
        append(buffer, to: &sentences)
        buffer = ""
        return sentences
    }

    private func append(_ raw: String, to sentences: inout [String]) {
        let spoken = SpokenText.clean(raw)
        if spoken.contains(where: { $0.isLetter || $0.isNumber }) { sentences.append(spoken) }
    }

    private func nextBoundary() -> String.Index? {
        var index = buffer.startIndex
        while index < buffer.endIndex {
            let character = buffer[index]
            let next = buffer.index(after: index)
            if character == "\n" { return next }
            if ".!?…".contains(character) {
                var end = next
                while end < buffer.endIndex, "\"'”’)*".contains(buffer[end]) { end = buffer.index(after: end) }
                // Wait for the space: "3." might turn into "3.5".
                guard end < buffer.endIndex else { return nil }
                if buffer[end].isWhitespace, !(character == "." && endsInAbbreviation(before: index)) { return end }
            }
            index = next
        }
        return nil
    }

    private func endsInAbbreviation(before index: String.Index) -> Bool {
        let lastWord = buffer[..<index].split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
        let word = lastWord.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "(\"'“‘"))
        // A list number ("1.") or an initial ("J. Smith") doesn't end a sentence.
        if buffer[..<index].trimmingCharacters(in: .whitespacesAndNewlines).allSatisfy(\.isNumber) { return true }
        if word.count == 1, word != "i", word.first?.isLetter == true { return true }
        return Self.abbreviations.contains(word)
    }
}

/// Removes anything that would sound odd read aloud.
public enum SpokenText {
    public static func clean(_ text: String) -> String {
        var result = text
        let rules: [(String, String)] = [
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"https?://\S+"#, "a link"),
            (#"(?m)^\s*(#{1,6}|[-*•])\s+"#, ""),
            (#"[*`]+"#, ""),
            (#"\s+"#, " "),
        ]
        for (pattern, replacement) in rules {
            result = result.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        result.unicodeScalars.removeAll { $0.properties.isEmojiPresentation }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
