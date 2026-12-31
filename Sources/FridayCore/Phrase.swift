import Foundation

/// Recognizes the short things you say to end a chat, like "Okay Friday, that's good".
public enum Phrase {
    static func words(in text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !($0.isLetter || $0.isNumber || $0 == "'") }
            .map(String.init)
    }

    private static let closers: Set<String> = [
        "stop", "stop it", "stop talking", "stop there", "that's good", "that's all", "that's it", "that's enough",
        "that's fine", "that will do", "that'll do", "that will be all", "that'll be all", "that's all for now",
        "all good", "all done", "i'm good", "i'm done", "we're done", "never mind", "nevermind", "cancel", "enough",
        "goodbye", "bye", "good night", "nothing", "nothing else", "no that's all", "no that's it", "no i'm good",
        "thank you", "thanks", "quiet", "be quiet", "dismissed",
    ]
    private static let filler: Set<String> = [
        "ok", "okay", "hey", "friday", "please", "now", "alright", "right", "great", "perfect", "cool", "well", "um", "uh",
    ]
    private static let thanks: Set<String> = ["thanks", "thank", "you"]

    /// True only when the whole sentence is a sign-off. "Stop the timer" isn't one.
    public static func isDismissal(_ text: String) -> Bool {
        let core = words(in: text).filter { !filler.contains($0) }
        guard !core.isEmpty, core.count <= 7 else { return false }
        if closers.contains(core.joined(separator: " ")) { return true }
        // "That's good, thank you"
        let withoutThanks = core.filter { !thanks.contains($0) }
        return withoutThanks.count < core.count
            && (withoutThanks.isEmpty || closers.contains(withoutThanks.joined(separator: " ")))
    }
}
