import AVFoundation
import FridayCore

/// Plays audio and reports how loud it is. Off the main actor because audio callbacks run elsewhere.
final class Player: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: VoiceSynthesizer.sampleRate, channels: 1)!

    init(onLevel: @escaping @Sendable (Float) -> Void) {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in onLevel(MicCapture.level(of: buffer)) }
        // Changing headphones stops the engine mid-sentence. Let go of the sentence instead of waiting forever.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [node] _ in
            DispatchQueue.global().async { node.stop() }
        }
    }

    /// Returns once the audio has been heard, or straight away if `stop()` is called.
    func play(_ samples: [Float]) async throws {
        guard !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        // Also restarts after headphones are plugged in or out, which stops the engine.
        if !engine.isRunning { try engine.start() }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            node.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in
                continuation.resume()
            }
            node.play()
        }
    }

    func stop() { node.stop() }

    func chime(_ chime: Chime) {
        let samples = chime.samples(sampleRate: VoiceSynthesizer.sampleRate)
        Task { try? await play(samples) }
    }
}

/// Speaks sentences in order, preparing the next one while the current one plays.
@MainActor
final class Speaker {
    private let synthesizer: VoiceSynthesizer
    private let player: Player
    private let voice: FridayVoice
    /// Called with true when talking starts and false when there's nothing left to say.
    private let onChange: (Bool) -> Void
    private var lastSynthesis: Task<[Float], Error>?
    private var lastPlayback: Task<Void, Error>?
    private var cancelled = false
    /// The sentence being heard right now, so Friday can ignore its own voice.
    private(set) var current: String?
    private var waiting = 0

    init(synthesizer: VoiceSynthesizer, player: Player, voice: FridayVoice, onChange: @escaping (Bool) -> Void) {
        self.synthesizer = synthesizer
        self.player = player
        self.voice = voice
        self.onChange = onChange
    }

    func say(_ sentence: String) {
        waiting += 1
        let previousSynthesis = lastSynthesis, previousPlayback = lastPlayback
        let synthesis = Task { [synthesizer, voice] in
            _ = await previousSynthesis?.result
            try Task.checkCancellation()
            return try await synthesizer.samples(for: sentence, voice: voice)
        }
        lastSynthesis = synthesis
        lastPlayback = Task { [weak self] in
            try await previousPlayback?.value
            let samples = try await synthesis.value
            guard let self, !self.cancelled else { throw CancellationError() }
            self.onChange(true)
            self.current = sentence
            defer { self.current = nil }
            try await self.player.play(samples)
            self.waiting -= 1
            if self.waiting == 0, !self.cancelled { self.onChange(false) }
        }
    }

    /// Waits until everything has been spoken.
    func finish() async throws { try await lastPlayback?.value }

    func stop() {
        cancelled = true
        lastSynthesis?.cancel()
        player.stop()
    }
}
