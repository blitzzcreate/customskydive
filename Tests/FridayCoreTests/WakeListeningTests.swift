import Foundation
import Testing

@testable import FridayCore

@Suite struct WakeGateTests {
    /// Runs a day in quarter-second pieces: (loudness, speech probability).
    func run(_ gate: inout WakeGate, _ pieces: [(Float, Float)]) -> (opened: [WakeGate.Decision], checks: Int) {
        var opened: [WakeGate.Decision] = [], checks = 0
        for (level, probability) in pieces {
            let check = gate.needsSpeechCheck(level: level)
            if check { checks += 1 }
            let decision = gate.step(speech: check ? probability : 0, level: level)
            if decision != .nothing { opened.append(decision) }
        }
        return (opened, checks)
    }

    @Test func silenceCostsNothing() {
        var gate = WakeGate()
        let hour = (0..<14_000).map { _ in (Float.random(in: -61 ... -59), Float(0)) }
        let result = run(&gate, hour)
        #expect(result.opened.isEmpty)
        #expect(result.checks < 20)
    }

    @Test func opensOnSpeechWithRunUp() {
        var gate = WakeGate()
        _ = run(&gate, Array(repeating: (-60, 0), count: 20))
        #expect(run(&gate, [(-35, 0.9), (-35, 0.9)]).opened == [.open(earlier: 2, lenient: false)])
    }

    @Test func noiseThatIsntSpeechDoesNotOpen() {
        var gate = WakeGate()
        #expect(run(&gate, Array(repeating: (-30, 0.1), count: 50)).opened.isEmpty)
    }

    @Test func leavesTheRestOfALongTalkAloneUntilAPause() {
        var gate = WakeGate()
        _ = run(&gate, Array(repeating: (-60, 0), count: 5) + [(-35, 0.9)])
        gate.closed()
        #expect(run(&gate, Array(repeating: (-35, 0.9), count: 100)).opened.isEmpty)
        #expect(run(&gate, [(-55, 0.1), (-35, 0.9)]).opened == [.open(earlier: 1, lenient: true)])
        gate.closed()
        #expect(run(&gate, [(-55, 0.1), (-55, 0.1), (-35, 0.9)]).opened == [.open(earlier: 2, lenient: false)])
    }

    @Test func hearsSomeoneNearerOverTheTelevision() {
        var gate = WakeGate()
        _ = run(&gate, [(-60, 0), (-42, 0.9)])
        gate.closed()
        #expect(run(&gate, Array(repeating: (-42, 0.9), count: 40)).opened.isEmpty)
        #expect(run(&gate, [(-28, 0.9)]).opened == [.open(earlier: 1, lenient: true)])
    }

    @Test func onlyTheVoiceIsCompared() {
        let voice = [Float](repeating: 0.2, count: 16_000), room = [Float](repeating: 0.001, count: 32_000)
        #expect(WakeAudio.voice(in: room + voice + room) == voice)
        #expect(WakeAudio.voice(in: [Float](repeating: 0, count: 9_000)).isEmpty)
        #expect(WakeAudio.voice(in: []).isEmpty)
    }

    @Test func piecesLoseNothing() {
        var chunker = WakeChunker()
        var rebuilt: [Float] = []
        for start in stride(from: 0, to: 20_000, by: 513) {
            rebuilt += chunker.add((start..<start + 513).map(Float.init)).flatMap { $0 }
        }
        #expect(rebuilt.count == 4 * WakeGate.chunkSize)
        #expect(rebuilt == (0..<rebuilt.count).map(Float.init))
    }
}

@Suite struct WakeTurnTests {
    /// Plays (transcript, is speech) in quarter-second pieces and returns everything that happened.
    func play(_ turn: inout WakeTurn, _ pieces: [(String, Bool)], spoken: [String] = []) -> [WakeTurn.Step] {
        var steps: [WakeTurn.Step] = []
        for (text, isSpeech) in pieces {
            let step = turn.heard(seconds: 0.256, isSpeech: isSpeech, transcript: text, spoken: spoken)
            if step != .wait { steps.append(step) }
            if step == .finish || step == .reject { break }
        }
        return steps
    }
    func quiet(_ text: String, _ count: Int = 40) -> [(String, Bool)] { Array(repeating: (text, false), count: count) }

    @Test func aRequestInOneBreath() {
        var turn = WakeTurn(lenient: false)
        let steps = play(&turn, [("Okay", true), ("Okay Friday", true), ("Okay Friday what's", true), ("Okay Friday what's the", true),
            ("Okay Friday what's the weather", true)] + quiet("Okay Friday what's the weather"))
        #expect(steps == [.waking, .hearing("what's the weather"), .finish])
        #expect(turn.conclude("Okay Friday, what's the weather?", isBusy: false) == .wake(rest: "what's the weather?"))
    }

    @Test func aRequestAfterWaitingForTheChime() {
        var turn = WakeTurn(lenient: false)
        let steps = play(&turn, [("Okay Friday", true)] + quiet("Okay Friday", 12) + [("Okay Friday", true), ("Okay Friday. Play", true),
            ("Okay Friday. Play jazz", true)] + quiet("Okay Friday. Play jazz"))
        #expect(steps == [.waking, .hearing("Play"), .hearing("Play jazz"), .finish])
    }

    @Test func nothingAfterTheWakePhrase() {
        var turn = WakeTurn(lenient: false)
        #expect(play(&turn, [("Okay Friday", true)] + quiet("Okay Friday")) == [.waking, .finish])
        #expect(turn.conclude("Okay Friday.", isBusy: false) == .wake(rest: ""))
    }

    @Test func fridayTheDayNeverWakesIt() {
        var turn = WakeTurn(lenient: false)
        let steps = play(&turn, [("Okay", true), ("Okay Friday", true), ("Okay Friday works", true), ("Okay Friday works for me", true),
            ("Okay Friday works for me", true)])
        #expect(steps == [.reject])
    }

    @Test func changesItsMindIfTheDayFollowsAPause() {
        var turn = WakeTurn(lenient: false)
        let steps = play(&turn, [("Okay Friday", true), ("Okay Friday", false), ("Okay Friday works for me", true)] + quiet("Okay Friday works for me"))
        #expect(steps == [.waking, .finish])
        #expect(turn.conclude("Okay, Friday works for me.", isBusy: false) == .ignored)
    }

    @Test func givesUpQuicklyOnOtherTalk() {
        var turn = WakeTurn(lenient: false)
        let words = "so I was telling him about the car".split(separator: " ")
        let steps = play(&turn, words.indices.map { (words[...$0].joined(separator: " "), true) })
        #expect(steps == [.reject])
    }

    @Test func givesALateRecognizerTimeToCatchUp() {
        var turn = WakeTurn(lenient: false)
        #expect(play(&turn, [("", true), ("", true), ("", true), ("", false), ("", false), ("Okay Friday", false)]) == [.settle, .waking])
    }

    @Test func goodNightAndStop() {
        var turn = WakeTurn(lenient: false)
        #expect(play(&turn, [("Good night Friday", true)] + quiet("Good night Friday")) == [.finish])
        #expect(turn.conclude("Good night, Friday.", isBusy: true) == .goodNight)
        #expect(turn.conclude("Okay Friday, that's good.", isBusy: true) == .stop)
        #expect(turn.conclude("Okay Friday, that's good.", isBusy: false) == .ignored)
    }

    @Test func stopsWhileFridayKeepsTalking() {
        var turn = WakeTurn(lenient: false)
        let line = "Paris is the capital of France and it sits on the Seine."
        let steps = play(&turn, [("Paris is the capital", true), ("Paris is the capital of France", true),
            ("Paris is the capital of France okay Friday", true), ("Paris is the capital of France okay Friday that's good", true)], spoken: [line])
        #expect(steps == [.waking])
        // Friday goes quiet when it wakes, and its own words are still in the transcript.
        let after = play(&turn, quiet("Paris is the capital of France okay Friday that's good"))
        #expect(after == [.finish])
        #expect(turn.conclude("Paris is the capital of France. Okay Friday, that's good.", isBusy: true) == .stop)
    }

    @Test func endsEvenIfTheTelevisionNeverStops() {
        var turn = WakeTurn(lenient: false)
        let steps = play(&turn, Array(repeating: ("Okay Friday play some jazz", true), count: 40))
        #expect(steps.last == .finish)
    }
}

@Suite struct WakePolicyTests {
    @Test func restsOnLowBatteryWithoutFlickering() {
        var power = WakePower()
        let saving = [(false, 0.3), (false, 0.2), (false, 0.23), (false, nil), (false, 0.23), (true, nil), (false, 0.9)].map {
            power.update(lowPowerMode: $0.0, battery: $0.1)
        }
        #expect(saving == [false, true, true, false, false, true, false])
    }

    @Test func waitsLongerAfterEachFailure() {
        var backoff = WakeBackoff()
        let delays = (0..<10).map { _ in backoff.nextDelay() }
        #expect(delays == delays.sorted() && delays.first == 1 && delays.last == 60)
        backoff.succeeded()
        let afterSuccess = backoff.nextDelay()
        #expect(afterSuccess == 1)
    }

    @Test func neverUsesHeadsetOrPhoneMicrophones() {
        let mac = WakeMicrophone(id: "mac", kind: .builtIn), usb = WakeMicrophone(id: "usb", kind: .other)
        let pods = WakeMicrophone(id: "pods", kind: .bluetooth), phone = WakeMicrophone(id: "phone", kind: .phone)
        #expect(WakeMicrophone.choices(from: [pods, phone, usb, mac], preferred: "pods") == [mac, usb])
        #expect(WakeMicrophone.choices(from: [mac, usb], preferred: "usb") == [usb, mac])
        #expect(WakeMicrophone.choices(from: [pods], preferred: "pods").isEmpty)
    }
}

@Suite struct WakeVoiceprintTests {
    /// A made-up voice: a fixed direction plus random variation, bigger for shorter speech.
    struct Voice {
        var direction: [Float]
        init(_ generator: inout SplitMix) { direction = (0..<192).map { _ in Float.random(in: -1...1, using: &generator) } }
        func say(variation: Float, _ generator: inout SplitMix) -> [Float] {
            direction.map { $0 + Float.random(in: -1...1, using: &generator) * variation }
        }
    }
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test func knowsTheOwnerAndNotSomeoneElse() throws {
        var generator = SplitMix(state: 1)
        let owner = Voice(&generator), other = Voice(&generator)
        let print = try WakeVoiceprint(model: "m", embeddings: (0..<4).map { _ in owner.say(variation: 0.6, &generator) })
        #expect(print.matches(owner.say(variation: 0.6, &generator), seconds: 3))
        #expect(print.matches(owner.say(variation: 1.8, &generator), seconds: 1))
        #expect(!print.matches(other.say(variation: 0.6, &generator), seconds: 3))
        #expect(!print.matches([1, 2, 3], seconds: 3))
    }

    @Test func isGentlerWithShortSpeech() throws {
        var generator = SplitMix(state: 2)
        let owner = Voice(&generator)
        let print = try WakeVoiceprint(model: "m", embeddings: (0..<3).map { _ in owner.say(variation: 0.3, &generator) })
        #expect(print.threshold(seconds: 1) < print.threshold(seconds: 2))
        #expect(print.threshold(seconds: 2) < print.threshold(seconds: 3))
        #expect(print.threshold(seconds: 3) == print.threshold(seconds: 20))
        #expect(print.matches(Voice(&generator).direction, seconds: 0.3))
    }

    @Test func refusesTwoPeopleOrTooLittle() {
        var generator = SplitMix(state: 3)
        let one = Voice(&generator).direction, two = Voice(&generator).direction
        #expect(throws: WakeVoiceprint.Problem.differentVoices) { try WakeVoiceprint(model: "m", embeddings: [one, one, two]) }
        #expect(throws: WakeVoiceprint.Problem.tooFewSamples) { try WakeVoiceprint(model: "m", embeddings: [one, one]) }
        #expect(throws: WakeVoiceprint.Problem.tooFewSamples) { try WakeVoiceprint(model: "m", embeddings: [one, one, [.nan]]) }
    }

    @Test func savesPrivately() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("voice/print.json")
        let print = try WakeVoiceprint(model: "m", embeddings: [[1, 0], [1, 0.1], [1, 0.2]])
        try print.save(to: url)
        try print.save(to: url)
        #expect(WakeVoiceprint.load(from: url, model: "m") == print)
        #expect(WakeVoiceprint.load(from: url, model: "newer") == nil)
        func permissions(_ path: String) throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
        }
        #expect(try permissions(url.path) == 0o600)
        #expect(try permissions(url.deletingLastPathComponent().path) == 0o700)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["print.json"])
    }

    @Test func enrolmentRepeatsPoorTries() {
        var enrolment = WakeEnrolment()
        #expect(enrolment.next == .say(WakeEnrolment.sentences[0]))
        let short = enrolment.heard(speechSeconds: 0.7, level: -30, peak: 0.3)
        #expect(!short.keep)
        #expect(enrolment.next == .say(WakeEnrolment.sentences[0]))
        let quiet = enrolment.heard(speechSeconds: 3, level: -60, peak: 0.01), loud = enrolment.heard(speechSeconds: 3, level: -5, peak: 1)
        #expect(!quiet.keep && !loud.keep)
        for _ in WakeEnrolment.sentences {
            let good = enrolment.heard(speechSeconds: 3, level: -30, peak: 0.3)
            #expect(good.keep)
        }
        #expect(enrolment.next == .done)
    }
}
