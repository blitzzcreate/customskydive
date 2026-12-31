import Foundation

/// Friday's sci-fi sounds, made in code so there are no audio files to license.
public enum Chime: CaseIterable, Sendable {
    case wake, done, error

    /// (start time, start pitch, end pitch, length)
    private var notes: [(Double, Double, Double, Double)] {
        switch self {
        // A low power-up sweep, then three quick notes climbing over it.
        case .wake: [(0, 130, 392, 0.42), (0.14, 784, 784, 0.12), (0.21, 1175, 1175, 0.12), (0.28, 1568, 1580, 0.34)]
        case .done: [(0, 880, 780, 0.14), (0.09, 587, 440, 0.28)]
        case .error: [(0, 220, 196, 0.2), (0.16, 185, 165, 0.3)]
        }
    }

    public func samples(sampleRate: Double) -> [Float] {
        let length = notes.map { $0.0 + $0.3 }.max()! + 0.05
        var output = [Float](repeating: 0, count: Int(length * sampleRate))
        for (start, from, to, duration) in notes {
            var phase = 0.0
            let first = Int(start * sampleRate), count = Int(duration * sampleRate)
            for index in 0..<count {
                let progress = Double(index) / Double(count)
                phase += 2 * .pi * (from + (to - from) * progress) / sampleRate
                let envelope = min(1, progress / 0.06) * pow(1 - progress, 2.2)
                // A slightly detuned overtone gives the shimmer.
                let wave = sin(phase) + 0.35 * sin(phase * 2.01) + 0.12 * sin(phase * 3.98)
                output[first + index] += Float(wave * envelope * 0.13)
            }
        }
        return output
    }
}
