import Foundation

/// Understands a spoken yes or no. Anything unclear is neither, so Friday asks again.
public enum Answer {
    private static let yes: Set<String> = [
        "yes", "yeah", "yep", "yup", "sure", "absolutely", "definitely", "correct", "approved", "confirm", "confirmed",
        "go ahead", "do it", "send it", "go for it", "that's fine", "sounds good", "yes please", "please do", "of course",
    ]
    private static let no = [
        "no", "nope", "nah", "don't", "do not", "stop", "cancel", "wait", "never", "not", "hold on", "nevermind",
        "negative", "leave it", "skip it",
    ]
    private static let filler: Set<String> = [
        "ok", "okay", "friday", "please", "um", "uh", "well", "then", "just", "now", "oh", "thanks", "thank", "you",
    ]

    public static func parse(_ text: String) -> Bool? {
        let words = Phrase.words(in: text)
        let padded = " " + words.joined(separator: " ") + " "
        // Any hint of a no wins: "yes, no wait".
        if no.contains(where: { padded.contains(" \($0) ") }) { return false }
        var rest = words.filter { !filler.contains($0) }
        guard !rest.isEmpty else { return nil }
        // Every word has to be part of a yes, so "yes but change the time" isn't one.
        while !rest.isEmpty {
            guard let length = (1...3).reversed().first(where: {
                $0 <= rest.count && yes.contains(rest.prefix($0).joined(separator: " "))
            }) else { return nil }
            rest.removeFirst(length)
        }
        return true
    }
}
