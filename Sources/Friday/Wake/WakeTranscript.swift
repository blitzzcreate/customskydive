import AVFoundation
import FridayCore
import Speech

/// Turns one short stretch of overheard audio into text with Apple's on-device recognition.
///
/// It's the same model as push-to-talk, so there's nothing more to download or keep in memory. Making one
/// ahead of time and calling `prepare()` means recognition starts right away.
@MainActor
final class WakeTranscript {
    private(set) var text = ""
    private(set) var failed = false
    private var finished = ""
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let converter: AVAudioConverter
    private let inputs: AsyncStream<AnalyzerInput>
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var reader: Task<Void, Error>?
    private var starting: Task<Void, Error>?

    private static let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    /// The language and audio format to use, or nil if Apple's English model isn't installed.
    static func setUp() async -> (locale: Locale, format: AVAudioFormat)? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let current = Locale.current.language.languageCode == .english ? Locale.current : Locale(identifier: "en-US")
        var match = await SpeechTranscriber.supportedLocale(equivalentTo: current)
        if match == nil { match = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let match,
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [Listener.transcriber(match)], considering: source)
        else { return nil }
        return (match, format)
    }

    init(locale: Locale, format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: Self.source, to: format) else { throw FridayError.speechUnavailable }
        converter.primeMethod = .none
        self.converter = converter
        self.format = format
        transcriber = Listener.transcriber(locale)
        analyzer = SpeechAnalyzer(
            modules: [transcriber], options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering))
        (inputs, input) = AsyncStream<AnalyzerInput>.makeStream()
    }

    func prepare() async { try? await analyzer.prepareToAnalyze(in: format) }

    /// Audio fed before recognition is up and running waits in line.
    func start() {
        let transcriber = transcriber, analyzer = analyzer, inputs = inputs
        reader = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.receive(String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                self?.failed = true
                throw error
            }
        }
        starting = Task { [weak self] in
            do { try await analyzer.start(inputSequence: inputs) } catch {
                self?.failed = true
                throw error
            }
        }
    }

    private func receive(_ new: String, isFinal: Bool) {
        if isFinal { finished += new }
        text = (isFinal ? finished : finished + new).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func feed(_ samples: [Float]) {
        if let buffer = Self.convert(samples, with: converter, to: format) { input.yield(AnalyzerInput(buffer: buffer)) }
    }

    /// Commits to what's been heard so far without ending.
    func settle() async {
        _ = try? await starting?.value
        try? await analyzer.finalize(through: nil)
    }

    func finish() async -> String {
        input.finish()
        do {
            try await starting?.value
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reader?.value
        } catch {
            await analyzer.cancelAndFinishNow()
        }
        return text
    }

    func cancel() {
        input.finish()
        reader?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }

    private nonisolated static func convert(_ samples: [Float], with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
            let converted = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(Double(samples.count) * format.sampleRate / converter.inputFormat.sampleRate) + 32)
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            guard let next = pending else {
                status.pointee = .noDataNow
                return nil
            }
            pending = nil
            status.pointee = .haveData
            return next
        }
        return error == nil && converted.frameLength > 0 ? converted : nil
    }
}
