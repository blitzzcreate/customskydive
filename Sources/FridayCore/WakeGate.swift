import Foundation

/// Decides, a quarter of a second at a time, when it's worth transcribing. Silence costs almost nothing.
///
/// First comes loudness against the room's usual noise, then the speech detector, and only then recognition.
/// Recognition looks at the start of each stretch of talk and gives up if it isn't "Okay Friday". In a long
/// conversation, or with the TV on, it looks again after each short pause or when someone nearer speaks up.
public struct WakeGate: Sendable {
    /// Samples per piece, at 16 kHz. The speech detector needs exactly this many.
    public static let chunkSize = 4096
    public static let chunkSeconds = Double(chunkSize) / 16_000

    public enum Decision: Equatable, Sendable {
        case nothing
        /// Start transcribing, beginning with this many earlier pieces so the first word isn't cut.
        case open(earlier: Int, lenient: Bool)
    }

    private enum State { case quiet, open, ignoring }

    private var state = State.quiet
    private var noise: Float = -50
    private var talk: Float?
    private var checksLeft = 0
    private var quietPieces = 2

    /// Speech probabilities that count as talking, and as a pause.
    public static let speech: Float = 0.5
    public static let silence: Float = 0.35

    public init() {}

    /// Loudness in decibels below full scale.
    public static func level(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -120 }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        return 10 * log10(max(power, 1e-12))
    }

    /// Whether this piece is loud enough to be worth running the speech detector on.
    public mutating func needsSpeechCheck(level: Float) -> Bool {
        let isLoud = level > max(noise + 5, -65)
        // Drops to a quieter room at once and creeps up to a louder one, but never so far that it misses a voice.
        noise = level < noise ? max(level, -80) : min(noise + 0.1, -45, level)
        if isLoud { checksLeft = 4 } else { checksLeft = max(0, checksLeft - 1) }
        return state == .open || checksLeft > 0
    }

    public mutating func step(speech probability: Float, level: Float) -> Decision {
        let quietBefore = quietPieces
        quietPieces = probability < Self.silence ? min(quietPieces + 1, 8) : 0
        let louder = talk.map { level > $0 + 8 } ?? false
        if probability >= Self.speech { talk = talk.map { $0 * 0.9 + level * 0.1 } ?? level }
        if quietPieces >= 8 { talk = nil }

        switch state {
        case .open: return .nothing
        case .ignoring where quietBefore == 0 && !louder: return .nothing
        case .quiet, .ignoring:
            guard probability >= Self.speech else {
                if quietPieces >= 2 { state = .quiet }
                return .nothing
            }
            state = .open
            let afterSilence = quietBefore >= 2
            return .open(earlier: afterSilence ? 2 : 1, lenient: !afterSilence)
        }
    }

    /// Call when transcription ends, so the rest of that stretch of talk is left alone.
    public mutating func closed() { state = quietPieces >= 2 ? .quiet : .ignoring }
}

public enum WakeAudio {
    /// Only the parts loud enough to be the main voice, so silence doesn't count as speech or blur a voiceprint.
    public static func voice(in samples: [Float]) -> [Float] {
        let size = 1600
        let frames = stride(from: 0, to: samples.count, by: size).map { Array(samples[$0..<min($0 + size, samples.count)]) }
        let levels = frames.map(WakeGate.level)
        guard let loudest = levels.max() else { return [] }
        let floor = max(loudest - 25, -60)
        return zip(frames, levels).filter { $0.1 >= floor }.flatMap(\.0)
    }
}

/// Collects microphone audio into pieces of the size the gate uses.
public struct WakeChunker: Sendable {
    private var pending: [Float] = []
    public init() {}

    public mutating func add(_ samples: [Float]) -> [[Float]] {
        pending += samples
        var chunks: [[Float]] = []
        while pending.count >= WakeGate.chunkSize {
            chunks.append(Array(pending.prefix(WakeGate.chunkSize)))
            pending.removeFirst(WakeGate.chunkSize)
        }
        return chunks
    }
}
