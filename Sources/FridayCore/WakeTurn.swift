/// What the wake listener tells the app.
public enum WakeEvent: Equatable, Sendable {
    /// "Okay Friday" was heard. More may follow, so show that you're listening and stop talking.
    case waking
    /// The request so far, while it's still being said.
    case hearing(String)
    /// Finished. `rest` is the request, or empty if nothing followed "Okay Friday".
    case wake(rest: String)
    case goodNight
    case stop
    /// It wasn't for Friday after all. Only follows `waking`.
    case ignored
}

/// Follows one stretch of talk from its first word and decides when to react, give up or finish.
///
/// It keeps the microphone from "Okay Friday" to the end of the request, so no words are lost by
/// switching to another recognizer halfway.
public struct WakeTurn: Sendable {
    public enum Step: Equatable, Sendable {
        case wait
        /// Ask the recognizer to commit to what it has heard so far.
        case settle
        case waking
        case hearing(String)
        case finish
        case reject
    }

    public private(set) var isAwake = false
    private let lenient: Bool
    private var elapsed = 0.0
    private var quiet = 0.0
    private var unchanged = 0.0
    private var settled = false
    private var transcript = ""
    private var lastRest = ""
    /// Kept for the whole turn, because Friday's words stay in the transcript after it stops.
    private var spoken: [String] = []

    static let shortPause = 0.5
    static let endOfRequest = 1.4
    static let waitForRequest = 6.0
    static let longest = 30.0

    public init(lenient: Bool) { self.lenient = lenient }

    /// - Parameters:
    ///   - seconds: How much more audio was heard.
    ///   - spoken: What Friday is saying or just said. Empty when it's silent.
    public mutating func heard(seconds: Double, isSpeech: Bool, transcript: String, spoken: [String] = []) -> Step {
        elapsed += seconds
        quiet = isSpeech ? 0 : quiet + seconds
        unchanged = transcript == self.transcript ? unchanged + seconds : 0
        self.transcript = transcript
        if isSpeech { settled = false }
        for sentence in spoken where !self.spoken.contains(sentence) { self.spoken.append(sentence) }
        let match = WakePhrase.match(transcript, lenient: lenient, spoken: self.spoken)
        return isAwake ? follow(match) : wake(match, transcript: transcript, overFriday: !self.spoken.isEmpty)
    }

    private mutating func wake(_ match: WakeMatch, transcript: String, overFriday: Bool) -> Step {
        let words = WakePhrase.wordCount(transcript)
        switch match {
        case .goodNight, .stop:
            // While Friday talks there may never be a pause to wait for.
            return quiet >= Self.shortPause || unchanged >= 1 || (overFriday && match == .stop) ? .finish : .wait
        case .wake(let rest):
            // One more word can turn this into "Okay Friday works for me", so wait for a pause or a second word.
            guard overFriday || quiet > 0 || unchanged >= Self.shortPause || WakePhrase.wordCount(rest) >= 2 else { return .wait }
            isAwake = true
            return .waking
        case .none:
            if overFriday { return quiet >= Self.endOfRequest || elapsed >= 20 ? .reject : .wait }
            if words >= (lenient ? 8 : 5) || (elapsed >= 3 && words >= 3) || elapsed >= 5 { return .reject }
            if quiet >= Self.shortPause, !settled {
                settled = true
                return .settle
            }
            return quiet >= Self.endOfRequest ? .reject : .wait
        }
    }

    private mutating func follow(_ match: WakeMatch) -> Step {
        if elapsed >= Self.longest { return .finish }
        switch match {
        case .none, .goodNight, .stop:
            return quiet >= Self.shortPause || unchanged >= 1 ? .finish : .wait
        case .wake(let rest) where rest.isEmpty:
            return min(quiet, unchanged) >= Self.waitForRequest || unchanged >= Self.waitForRequest * 2 ? .finish : .wait
        case .wake(let rest):
            // `unchanged` alone ends it when a TV or someone else keeps talking.
            if (quiet >= Self.endOfRequest && unchanged >= Self.shortPause) || unchanged >= 2.5 { return .finish }
            guard rest != lastRest else { return .wait }
            lastRest = rest
            return .hearing(rest)
        }
    }

    /// The outcome, from the recognizer's final text.
    /// - Parameter isBusy: Friday is talking or working, so there's something to stop.
    public func conclude(_ text: String, isBusy: Bool) -> WakeEvent {
        switch WakePhrase.match(text, lenient: lenient, spoken: spoken) {
        case .none: .ignored
        case .wake(let rest): .wake(rest: rest)
        case .goodNight: .goodNight
        case .stop: isBusy ? .stop : .ignored
        }
    }
}

/// Remembers what Friday said in the last few seconds, because recognition runs a little behind.
public struct SpokenMemory: Sendable {
    private var recent: [(sentence: String, seconds: Double)] = []
    private static let keep = 3.0
    public init() {}

    public mutating func update(speaking sentence: String?, seconds: Double) {
        for index in recent.indices { recent[index].seconds += seconds }
        recent.removeAll { $0.seconds > Self.keep }
        guard let sentence, !sentence.isEmpty else { return }
        recent.removeAll { $0.sentence == sentence }
        recent.append((sentence, 0))
    }

    /// Recent sentences, plus neighbours joined so a phrase can't slip through between two of them.
    public var sentences: [String] {
        let each = recent.map(\.sentence)
        return each.count > 1 ? each + [each.joined(separator: " ")] : each
    }
}
