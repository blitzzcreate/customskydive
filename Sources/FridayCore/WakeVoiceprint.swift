import Foundation

/// Numbers that describe how someone's voice sounds. Audio can't be recovered from them.
public struct WakeVoiceprint: Codable, Equatable, Sendable {
    /// Which model made it. Prints from different models can't be compared.
    public var model: String
    public var samples: [[Float]]
    /// How alike the owner's own samples were, which shows how strict it can be.
    public var consistency: Float

    public enum Problem: LocalizedError, Equatable {
        case tooFewSamples, differentVoices

        public var errorDescription: String? {
            switch self {
            case .tooFewSamples: "I need a few more sentences to learn your voice."
            case .differentVoices: "Those didn't sound like the same person. Try again somewhere quieter, with only you talking."
            }
        }
    }

    public static let samplesNeeded = 3

    public init(model: String, embeddings: [[Float]]) throws {
        let samples = embeddings.map(Self.normalized).filter { !$0.isEmpty }
        guard samples.count >= Self.samplesNeeded, Set(samples.map(\.count)).count == 1 else { throw Problem.tooFewSamples }
        // Each sample against the average of the others, as a new recording will be later.
        let scores = samples.indices.map { index in
            Self.similarity(samples[index], Self.average(samples.enumerated().filter { $0.offset != index }.map(\.element)))
        }
        let consistency = scores.reduce(0, +) / Float(scores.count)
        guard scores.min()! >= 0.3, consistency >= 0.4 else { throw Problem.differentVoices }
        self.model = model
        self.samples = samples
        self.consistency = consistency
    }

    /// From -1 to 1. The average is steadier, but a short phrase may match one sample of the same phrase better.
    public func similarity(to embedding: [Float]) -> Float {
        let other = Self.normalized(embedding)
        guard other.count == samples.first?.count else { return -1 }
        let best = samples.map { Self.similarity($0, other) }.max() ?? -1
        return max(Self.similarity(Self.average(samples), other), best)
    }

    /// Below half a second there's too little voice to judge.
    public static let shortestUsefulSpeech = 0.5

    /// How alike a voice must be. Shorter speech gives rougher prints, so it's judged more gently.
    /// It leans towards letting the owner in: risky actions ask for approval separately.
    public func threshold(seconds: Double) -> Float {
        let strict = min(max(consistency - 0.3, 0.28), 0.38)
        let lenient: Float = 0.2
        let amount = Float(min(max((seconds - 1) / 2, 0), 1))
        return lenient + (strict - lenient) * amount
    }

    public func matches(_ embedding: [Float], seconds: Double) -> Bool {
        seconds < Self.shortestUsefulSpeech || similarity(to: embedding) >= threshold(seconds: seconds)
    }

    // MARK: - Vectors

    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length.isFinite && length > 1e-6 ? vector.map { $0 / length } : []
    }

    static func average(_ vectors: [[Float]]) -> [Float] {
        guard let first = vectors.first else { return [] }
        return normalized(vectors.dropFirst().reduce(first) { zip($0, $1).map(+) })
    }

    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        a.count == b.count ? zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } : -1
    }

    // MARK: - Storage

    /// Readable only by this user.
    public func save(to url: URL) throws {
        let files = FileManager.default
        let folder = url.deletingLastPathComponent()
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let data = try JSONEncoder().encode(self)
        // Made private before anything is in it, then swapped into place.
        let draft = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard files.createFile(atPath: draft.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            try files.moveItem(at: draft, to: url)
        } catch {
            try? files.removeItem(at: draft)
            throw error
        }
    }

    public static func load(from url: URL, model: String) -> WakeVoiceprint? {
        guard let data = try? Data(contentsOf: url), let print = try? JSONDecoder().decode(Self.self, from: data),
            print.model == model, print.samples.count >= samplesNeeded
        else { return nil }
        return print
    }
}

/// Teaching Friday your voice: what to say, and whether each try is good enough to keep.
public struct WakeEnrolment: Sendable {
    /// Two of these start with the phrases it will hear most, because matching words match better.
    public static let sentences = [
        "Okay Friday, what's on my calendar this afternoon?",
        "Okay Friday, turn the music down and open my notes.",
        "Good night Friday, I'll see you again tomorrow morning.",
        "The quick brown fox jumps over the lazy dog while the band plays on.",
    ]

    public enum Next: Equatable, Sendable {
        case say(String)
        /// Same sentence again, with the reason.
        case again(String, because: String)
        case done
    }

    private var kept = 0
    public init() {}

    public var next: Next { kept < Self.sentences.count ? .say(Self.sentences[kept]) : .done }

    /// - Parameters:
    ///   - speechSeconds: How much of the recording was speech.
    ///   - level: Its loudness in decibels.
    ///   - peak: Its loudest sample, where 1 is distorted.
    public mutating func heard(speechSeconds: Double, level: Float, peak: Float) -> (keep: Bool, next: Next) {
        guard kept < Self.sentences.count else { return (false, .done) }
        let sentence = Self.sentences[kept]
        if speechSeconds < 1.5 { return (false, .again(sentence, because: "I only caught part of that.")) }
        if level < -50 { return (false, .again(sentence, because: "That was a bit quiet. Try closer to your Mac.")) }
        if peak >= 0.99 { return (false, .again(sentence, because: "That was a bit loud. Try a little further away.")) }
        kept += 1
        return (true, next)
    }
}
