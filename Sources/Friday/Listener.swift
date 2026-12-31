import AVFoundation
import Speech

enum FridayError: LocalizedError {
    case noMicrophone, microphoneDenied, speechUnavailable, voiceNotReady

    var errorDescription: String? {
        switch self {
        case .noMicrophone: "I can't find a working microphone."
        case .microphoneDenied:
            "I'm not allowed to use the microphone. Turn on Friday in System Settings > Privacy & Security > Microphone."
        case .speechUnavailable: "Speech recognition isn't available on this Mac."
        case .voiceNotReady: "My voice is still getting ready."
        }
    }
}

/// Turns speech into text with Apple's on-device recognition. Audio never leaves the Mac.
@MainActor
final class Listener {
    private var locale: Locale?

    /// Asks for the microphone and downloads Apple's English speech model if it's missing.
    func prepare() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw FridayError.microphoneDenied }
        try await prepareRecognition()
    }

    func prepareRecognition() async throws {
        guard SpeechTranscriber.isAvailable else { throw FridayError.speechUnavailable }
        let current = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        var match = await SpeechTranscriber.supportedLocale(equivalentTo: current)
        if match == nil { match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let match else { throw FridayError.speechUnavailable }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [Self.transcriber(match)]) {
            try await request.downloadAndInstall()
        }
        locale = match
    }

    static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [])
    }

    func listen(onLevel: @escaping @Sendable (Float) -> Void) async throws -> ListeningSession {
        guard let locale else { throw FridayError.speechUnavailable }
        return try await ListeningSession(transcriber: Self.transcriber(locale), onLevel: onLevel)
    }

    /// Used by the self-test.
    func transcribe(file: AVAudioFile) async throws -> String {
        guard let locale else { throw FridayError.speechUnavailable }
        let transcriber = Self.transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let reader = Task {
            var text = ""
            for try await result in transcriber.results where result.isFinal { text += String(result.text.characters) }
            return text
        }
        if let end = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await reader.value
    }
}

/// One stretch of listening, from the mic turning on to the finished text.
@MainActor
final class ListeningSession {
    /// Everything heard so far, including words that may still change.
    private(set) var transcript = ""
    private(set) var lastChange = ContinuousClock.now
    private var finished = ""
    private let analyzer: SpeechAnalyzer
    private let mic: MicCapture
    private var reader: Task<Void, Error>?
    private var stopped = false
    var voice: VoiceSample { mic.voice }

    fileprivate init(transcriber: SpeechTranscriber, onLevel: @escaping @Sendable (Float) -> Void) async throws {
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw FridayError.speechUnavailable
        }
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        mic = MicCapture(target: format, output: continuation, onLevel: onLevel)
        // The mic starts first; anything said while recognition warms up waits in the stream.
        try mic.start()
        reader = Task { [weak self] in
            for try await result in transcriber.results {
                self?.receive(String(result.text.characters), isFinal: result.isFinal)
            }
        }
        do {
            try await analyzer.start(inputSequence: inputs)
        } catch {
            mic.stop()
            throw error
        }
    }

    private func receive(_ text: String, isFinal: Bool) {
        if isFinal { finished += text }
        let latest = (isFinal ? finished : finished + text).trimmingCharacters(in: .whitespacesAndNewlines)
        if latest != transcript {
            transcript = latest
            lastChange = .now
        }
    }

    /// Turns the mic off and returns the final text.
    func finish() async -> String {
        guard !stopped else { return transcript }
        stopped = true
        mic.stop()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reader?.value
        } catch {
            await analyzer.cancelAndFinishNow()
        }
        return transcript
    }

    func cancel() {
        guard !stopped else { return }
        stopped = true
        mic.stop()
        reader?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}
