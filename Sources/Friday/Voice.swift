import FluidAudio
import Foundation

/// The British men Friday can sound like. All are free and run on this Mac.
enum FridayVoice: String, CaseIterable, Sendable {
    /// A small model trained on Kokoro's voices, with proper British pronunciation.
    case fable
    /// The full Kokoro voices. Richer, but this library gives them American pronunciation.
    case george = "bm_george"
    case daniel = "bm_daniel"
    case lewis = "bm_lewis"

    var title: String {
        switch self {
        case .fable: "Fable (British pronunciation)"
        case .george: "George (Kokoro)"
        case .daniel: "Daniel (Kokoro)"
        case .lewis: "Lewis (Kokoro)"
        }
    }
}

/// Turns sentences into audio. Models download the first time a voice is used.
actor VoiceSynthesizer {
    static let sampleRate = 24_000.0
    private var paradee: ParadeeManager?
    private var kokoro: KokoroAneManager?

    func prepare(_ voice: FridayVoice) async throws {
        switch voice {
        case .fable:
            guard paradee == nil else { return }
            let manager = ParadeeManager()
            try await manager.initialize(voices: [.bmFable])
            _ = try await manager.synthesize(text: "Ready.", voice: .bmFable)
            paradee = manager
        case .george, .daniel, .lewis:
            if kokoro == nil {
                let manager = KokoroAneManager(defaultVoice: voice.rawValue)
                try await manager.initialize()
                kokoro = manager
            }
            _ = try await kokoro?.synthesizeDetailed(text: "Ready.", voice: voice.rawValue)
        }
    }

    func samples(for text: String, voice: FridayVoice) async throws -> [Float] {
        switch voice {
        case .fable:
            guard let paradee else { throw FridayError.voiceNotReady }
            return try await paradee.synthesize(text: text, voice: .bmFable)
        case .george, .daniel, .lewis:
            guard let kokoro else { throw FridayError.voiceNotReady }
            return try await kokoro.synthesizeDetailed(text: text, voice: voice.rawValue).samples
        }
    }
}
