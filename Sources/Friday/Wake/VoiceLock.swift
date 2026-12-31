import AVFoundation
import FluidAudio
import FridayCore

/// Checks that it's the owner talking. With no voiceprint saved, everyone is allowed.
///
/// This keeps the TV and other people from setting Friday off. It isn't security: a recording of the
/// owner would pass, which is why risky actions ask for approval or Touch ID.
@MainActor
final class VoiceLock {
    private static let model = "campplus-v2"
    private static let file = URL.applicationSupportDirectory.appending(path: "Friday/voice/voiceprint.json")

    private var voiceprint = WakeVoiceprint.load(from: file, model: model)
    private var loading: Task<CampPlusEmbedder, Error>?

    var isEnrolled: Bool { voiceprint != nil }

    /// Loads the model early so the first check is quick. Does nothing if there's no voiceprint.
    func prepare() async { if isEnrolled { _ = try? await embedder() } }

    /// Learns a voice from a few 16 kHz recordings of one sentence each. Only the voiceprint is kept.
    func enrol(from recordings: [[Float]]) async throws {
        let embedder = try await embedder()
        var embeddings: [[Float]] = []
        for recording in recordings { embeddings.append(try await embedder.embed(audio: WakeAudio.voice(in: recording))) }
        let new = try WakeVoiceprint(model: Self.model, embeddings: embeddings)
        try new.save(to: Self.file)
        voiceprint = new
    }

    /// Takes 16 kHz audio. If the check itself can't run, the answer is yes, so a failed download
    /// can't lock the owner out.
    func matches(_ samples: [Float]) async -> Bool {
        guard let voiceprint else { return true }
        let voice = WakeAudio.voice(in: samples)
        let seconds = Double(voice.count) / 16_000
        guard seconds >= WakeVoiceprint.shortestUsefulSpeech, let embedder = try? await embedder(),
            let embedding = try? await embedder.embed(audio: voice)
        else { return true }
        return voiceprint.matches(embedding, seconds: seconds)
    }

    func delete() throws {
        if FileManager.default.fileExists(atPath: Self.file.path) { try FileManager.default.removeItem(at: Self.file) }
        voiceprint = nil
    }

    private func embedder() async throws -> CampPlusEmbedder {
        if let loading { return try await loading.value }
        let task = Task { try await CampPlusEmbedder.load() }
        loading = task
        do { return try await task.value } catch {
            loading = nil
            throw error
        }
    }
}

/// Keeps a copy of push-to-talk audio in memory so `VoiceLock` can check it.
/// Give it the 16 kHz buffers made for speech recognition. Called on an audio thread.
final class VoiceSample: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Float] = []
    private static let longest = 16_000 * 15

    var samples: [Float] { lock.withLock { stored } }

    func add(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.sampleRate == 16_000 else { return }
        let count = Int(buffer.frameLength), step = buffer.stride
        lock.withLock {
            guard stored.count < Self.longest else { return }
            if let floats = buffer.floatChannelData?[0] {
                for index in 0..<count { stored.append(floats[index * step]) }
            } else if let integers = buffer.int16ChannelData?[0] {
                for index in 0..<count { stored.append(Float(integers[index * step]) / 32_768) }
            }
        }
    }
}
