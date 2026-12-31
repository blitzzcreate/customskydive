import AVFoundation
import CoreAudio
import FridayCore

/// A quarter second of 16 kHz audio.
struct WakePiece: Sendable {
    let samples: [Float]
    let level: Float
    /// Exactly silent, which a working microphone never is.
    let isDead: Bool
}

/// Reads one chosen microphone for as long as it lasts. `pieces` ends when the microphone goes away.
///
/// AVCaptureSession rather than AVAudioEngine: it can use the Mac's own microphone while a Bluetooth headset
/// is the default, it says when the device is lost, and it never touches the speakers, so music isn't ducked.
/// `session` is only touched on `control`, and `chunker` only on `audio`.
final class WakeMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let pieces: AsyncStream<WakePiece>
    private let output: AsyncStream<WakePiece>.Continuation
    private let control = DispatchQueue(label: "friday.wake.control")
    private let audio = DispatchQueue(label: "friday.wake.audio")
    private var session: AVCaptureSession?
    private var observers: [NSObjectProtocol] = []
    private var chunker = WakeChunker()

    override init() {
        // Half a minute is plenty if something downstream is slow. After that, old audio is dropped.
        (pieces, output) = AsyncStream<WakePiece>.makeStream(bufferingPolicy: .bufferingNewest(120))
        super.init()
    }

    /// Microphones this Mac has right now, best first.
    static func choices() -> [WakeMicrophone] {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
        let all = found.devices.map { WakeMicrophone(id: $0.uniqueID, kind: kind(of: $0)) }
        return WakeMicrophone.choices(from: all, preferred: AVCaptureDevice.default(for: .audio)?.uniqueID)
    }

    private static func kind(of device: AVCaptureDevice) -> WakeMicrophone.Kind {
        switch UInt32(bitPattern: device.transportType) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: .phone
        default: .other
        }
    }

    func start(_ id: String) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            control.async { done.resume(with: Result { try self.begin(id) }) }
        }
    }

    func stop() {
        output.finish()
        control.async {
            for observer in self.observers { NotificationCenter.default.removeObserver(observer) }
            self.observers = []
            self.session?.stopRunning()
            self.session = nil
        }
    }

    private func begin(_ id: String) throws {
        guard let device = AVCaptureDevice(uniqueID: id) else { throw FridayError.noMicrophone }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let data = AVCaptureAudioDataOutput()
        data.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        data.setSampleBufferDelegate(self, queue: audio)
        guard session.canAddInput(input), session.canAddOutput(data) else { throw FridayError.noMicrophone }
        session.addInput(input)
        session.addOutput(data)

        let output = output
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { _ in output.finish() },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { note in
                if (note.object as? AVCaptureDevice)?.uniqueID == id { output.finish() }
            },
        ]
        self.session = session
        session.startRunning()
        guard session.isRunning else { throw FridayError.noMicrophone }
    }

    func captureOutput(_ captureOutput: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let bytes = CMBlockBufferGetDataLength(block)
        guard bytes >= 4 else { return }
        var samples = [Float](repeating: 0, count: bytes / 4)
        let status = samples.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        guard status == kCMBlockBufferNoErr else { return }
        for chunk in chunker.add(samples) {
            output.yield(WakePiece(samples: chunk, level: WakeGate.level(chunk), isDead: chunk.allSatisfy { $0 == 0 }))
        }
    }
}

/// Tells you when a microphone or headset comes or goes, or the default one changes.
enum AudioDevices {
    static func onChange(_ action: @escaping @Sendable () -> Void) {
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in action() }
        }
    }
}
