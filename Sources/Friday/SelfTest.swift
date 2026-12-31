import AVFoundation
import AppKit
import FridayCore
import SwiftUI

/// `Friday --self-test [folder]` checks the voice, speech recognition and orb without a microphone.
/// Exits with 1 if something that should work doesn't.
@MainActor
enum SelfTest {
    static func run() async {
        let folder = URL(fileURLWithPath: CommandLine.arguments.last!.hasPrefix("--") ? "/tmp" : CommandLine.arguments.last!)
        var failed = false
        func report(_ name: String, _ result: String, ok: Bool = true) {
            print("\(ok ? "PASS" : "FAIL") \(name): \(result)")
            if !ok { failed = true }
        }
        setvbuf(stdout, nil, _IONBF, 0)

        do {
            try drawOrb(to: folder.appending(path: "orb.png"))
            report("orb", "drawn in every color")
        } catch { report("orb", "\(error)", ok: false) }

        do {
            try TeachPreview.draw(to: folder.appending(path: "teach.png"))
            report("teaching marks", "drawn")
        } catch { report("teaching marks", "\(error)", ok: false) }

        await checkTools { report($0, $1, ok: $2) }

        let line = "Good evening, Sir. The weather in London is dreadful, as is tradition."
        for voice in [FridayVoice.fable, .george] {
            do {
                let synthesizer = VoiceSynthesizer()
                try await synthesizer.prepare(voice)
                let started = Date()
                let samples = try await synthesizer.samples(for: line, voice: voice)
                let seconds = Double(samples.count) / VoiceSynthesizer.sampleRate
                let peak = samples.map(abs).max() ?? 0
                report("voice \(voice.rawValue)", String(format: "%.1fs of audio in %.2fs, peak %.2f", seconds, Date().timeIntervalSince(started), peak),
                    ok: seconds > 2 && seconds < 12 && peak > 0.05)
                let file = folder.appending(path: "\(voice.rawValue).wav")
                try save(samples, to: file)
                await hear(file, report: { report("hearing \(voice.rawValue)", $0, ok: $1) })
            } catch { report("voice \(voice.rawValue)", "\(error)", ok: false) }
        }
        exit(failed ? 1 : 0)
    }

    /// Reaches the real tools the way Claude does, through a second copy of this program.
    private static func checkTools(report: (String, String, Bool) -> Void) async {
        let path = "/tmp/friday-test-\(ProcessInfo.processInfo.processIdentifier).sock"
        let services = RoutineServices(isBusy: { true }, say: { _ in }, brief: { _ in false })
        let overlay = TeachOverlay()
        let server = ToolServer(approver: ControllerApprover())
        await server.add(MacTools.all() + AppTools.all() + services.tools)
        await server.add(TeachOverlay.tools(overlay: overlay, resolveElement: { _ in .zero }, resolveImageRect: { $0 }))
        do {
            try ToolBridge.listen(path: path, token: "test", server: server)
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--bridge", path]
            process.environment = [ToolBridge.tokenVariable: "test"]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            func ask(_ message: JSON) async -> JSON {
                try? input.fileHandleForWriting.write(contentsOf: message.data + [0x0A])
                do { for try await line in output.fileHandleForReading.bytes.lines { return JSON(data: Data(line.utf8)) ?? .null } } catch {}
                return .null
            }
            let tools = await ask(["id": 1, "method": "tools/list"])["result"]["tools"].array ?? []
            let names = tools.compactMap { $0["name"].string }
            report("tools", "\(names.count): \(names.joined(separator: " "))", names.count > 30 && Set(names).count == names.count)
            process.terminate()
            for (name, arguments) in [("list_windows", [:]), ("read_screen", ["app": "Finder"]), ("list_folder", ["path": "/Applications"])] as [(String, JSON)] {
                let result = await server.call(name, arguments)
                if case .text(let text)? = result.content.first {
                    // Without permission these explain themselves, which is also worth seeing.
                    print("INFO \(name): \(text.prefix(400).replacingOccurrences(of: "\n", with: " | "))")
                }
            }
        } catch { report("tools", "\(error)", false) }
    }

    private static func hear(_ file: URL, report: (String, Bool) -> Void) async {
        do {
            let listener = Listener()
            try await listener.prepareRecognition()
            let text = try await listener.transcribe(file: AVAudioFile(forReading: file))
            report("\"\(text)\"", text.lowercased().contains("weather in london"))
        } catch FridayError.speechUnavailable {
            report("skipped, this Mac has no speech model (normal on a virtual machine)", true)
        } catch { report("\(error)", false) }
    }

    private static func save(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: VoiceSynthesizer.sampleRate, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private static func drawOrb(to url: URL) throws {
        let view = HStack(spacing: 4) {
            ForEach(OrbState.allCases, id: \.self) { state in
                VStack(spacing: 0) {
                    OrbFrame(state: state, level: state == .listening || state == .speaking ? 0.5 : 0, time: 3.7)
                    Text(state.rawValue).font(.system(size: 11)).foregroundStyle(.white)
                }
            }
        }
        .padding(10)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }
}
