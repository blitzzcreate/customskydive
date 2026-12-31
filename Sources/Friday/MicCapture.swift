import AVFoundation
import Speech

/// Reads the microphone and hands it on in the format speech recognition wants.
///
/// The tap runs on an audio thread, so this class stays off the main actor. `converter` is only
/// touched by the tap while running, and only after `stop()` otherwise.
final class MicCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let target: AVAudioFormat
    private let output: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: @Sendable (Float) -> Void
    private var converter: AVAudioConverter?
    /// What was said, kept only long enough to check whose voice it is.
    let voice = VoiceSample()

    init(
        target: AVAudioFormat, output: AsyncStream<AnalyzerInput>.Continuation,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.target = target
        self.output = output
        self.onLevel = onLevel
    }

    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FridayError.noMicrophone }
        guard let converter = AVAudioConverter(from: format, to: target) else { throw FridayError.noMicrophone }
        converter.primeMethod = .none
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        output.finish()
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        onLevel(Self.level(of: buffer))
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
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
        guard error == nil, converted.frameLength > 0 else { return }
        voice.add(converted)
        output.yield(AnalyzerInput(buffer: converted))
    }

    /// Loudness from 0 to 1, for the orb.
    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += channel[index] * channel[index] }
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-9))
        return min(1, max(0, (decibels + 55) / 45))
    }
}
