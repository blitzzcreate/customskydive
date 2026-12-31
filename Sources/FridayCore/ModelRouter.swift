import Foundation

/// Picks the quick model for simple requests and the stronger one for hard ones.
public enum ModelTier: String, Sendable {
    case fast = "haiku"
    case deep = "opus"
}

public enum ModelRouter {
    private static let hardPhrases = [
        "think hard", "think carefully", "step by step", "explain", "why does", "why do", "why is", "how does",
        "compare", "pros and cons", "difference between", "help me understand", "help me write", "write me",
        "write a", "draft", "essay", "plan", "strategy", "solve", "prove", "derive", "calculate", "homework",
        "quiz me", "analyze", "analyse", "review", "summarize", "summarise", "debug", "should i",
    ]

    public static func tier(for text: String) -> ModelTier {
        let words = Phrase.words(in: text)
        if words.count > 35 { return .deep }
        let padded = " " + words.joined(separator: " ") + " "
        return hardPhrases.contains { padded.contains(" \($0) ") } ? .deep : .fast
    }
}
