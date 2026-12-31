import AVFoundation
import AppKit
import CoreML
import FluidAudio
import FridayCore
import IOKit.ps

/// Listens all day for "Okay Friday" and "Good night Friday", and for "Okay Friday, that's good" while Friday
/// is busy. Audio stays in memory on this Mac and is dropped within seconds.
///
/// It shows nothing itself. Set the closures, then call `start()` once speech recognition is ready.
@MainActor
final class WakeListener {
    enum Status: Equatable {
        case off, starting, listening
        /// Push-to-talk or a follow-up has the microphone.
        case paused
        case savingBattery
        /// Waiting to try again. The message says why.
        case waiting(String)

        /// For the menu.
        var title: String {
            switch self {
            case .off: "Off"
            case .starting: "Getting ready"
            case .listening: "Listening"
            case .paused: "Paused while you talk"
            case .savingBattery: "Paused to save battery"
            case .waiting(let reason): reason
            }
        }
    }

    var onEvent: (WakeEvent) -> Void = { _ in }
    /// Friday is thinking, working or talking, so there's something to stop.
    var isBusy: () -> Bool = { false }
    /// The sentence coming out of the speakers right now.
    var spokenText: () -> String? = { nil }

    let lock: VoiceLock
    private(set) var status = Status.off

    /// The menu switch. macOS shows the orange microphone dot the whole time this is on.
    var isEnabled = UserDefaults.standard.object(forKey: "wakeListening") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "wakeListening")
            update()
        }
    }

    private var isStarted = false
    private var isPaused = false
    private var isAsleep = false
    private var power = WakePower()
    private var backoff = WakeBackoff()
    private var isWatching = false

    /// Goes up whenever listening stops, so older work knows to give up.
    private var run = 0
    private var task: Task<Void, Never>?
    private var microphone: String?
    private var deadMicrophones: Set<String> = []
    private var lastPiece = ContinuousClock.now

    private var detector: VadManager?
    private var detectorState = VadStreamState.initial()
    private var speech: (locale: Locale, format: AVAudioFormat)?

    private var gate = WakeGate()
    private var memory = SpokenMemory()
    private var recent: [[Float]] = []
    private var turn: WakeTurn?
    private var transcript: WakeTranscript?
    private var spare: WakeTranscript?
    private var voice: [Float] = []
    /// Friday was talking when it was woken, so that audio is a mix of two voices.
    private var wokenOverFriday = false
    /// Noted before `waking`, because the app may stop what it's doing as soon as it hears that.
    private var wasBusy = false
    private var isReporting = false

    init(lock: VoiceLock) { self.lock = lock }

    // MARK: - Controls

    func start() {
        isStarted = true
        watchTheMac()
        checkPower()
        update()
    }

    func stop() {
        isStarted = false
        update()
    }

    func pause() {
        isPaused = true
        update()
    }

    func resume() {
        isPaused = false
        update()
    }

    /// Drops whatever is being heard, for Escape or a click on the orb. Keeps listening for the next one.
    func cancelTurn() {
        guard turn != nil, !isReporting else { return }
        restart()
    }

    /// `cancelTurn()` does nothing meanwhile, so stopping everything in response to `waking` is safe.
    private func report(_ event: WakeEvent) {
        isReporting = true
        onEvent(event)
        isReporting = false
    }

    private func update() {
        let resting: Status? =
            if !isStarted || !isEnabled { .off } else if isPaused || isAsleep { .paused } else if power.isSaving { .savingBattery } else { nil }
        if let resting {
            end()
            status = resting
        } else if task == nil {
            begin()
        }
    }

    private func begin() {
        run += 1
        let current = run
        status = .starting
        task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await self?.listen(run: current) } catch {
                    guard let self, current == self.run else { return }
                    self.clearTurn()
                    self.status = .waiting(error.localizedDescription)
                }
                guard let self, current == self.run else { return }
                let delay = self.backoff.nextDelay()
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func end() {
        run += 1
        task?.cancel()
        task = nil
        microphone = nil
        clearTurn()
        spare?.cancel()
        spare = nil
    }

    private func restart() {
        end()
        update()
    }

    private func clearTurn() {
        transcript?.cancel()
        transcript = nil
        turn = nil
        voice = []
        recent = []
        wokenOverFriday = false
        gate = WakeGate()
        detectorState = .initial()
    }

    // MARK: - Listening

    /// Returns only when cancelled. Losing the microphone is an error, so it gets retried.
    private func listen(run current: Int) async throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw FridayError.microphoneDenied }
        if speech == nil { speech = await WakeTranscript.setUp() }
        guard speech != nil else { throw FridayError.speechUnavailable }
        // If this can't download yet, loudness alone decides what to transcribe until the next restart.
        if detector == nil { detector = try? await VadManager(config: VadConfig(computeUnits: .cpuOnly)) }
        await lock.prepare()
        try check(current)
        await makeSpare()
        try check(current)

        let choices = WakeMic.choices()
        guard !choices.isEmpty else { throw FridayError.noMicrophone }
        guard let choice = choices.first(where: { !deadMicrophones.contains($0.id) }) else {
            deadMicrophones = []
            throw FridayError.noMicrophone
        }
        let mic = WakeMic()
        defer { mic.stop() }
        try await mic.start(choice.id)
        try check(current)
        microphone = choice.id
        lastPiece = .now
        status = .listening

        var heard = 0, dead = 0
        for await piece in mic.pieces {
            try check(current)
            lastPiece = .now
            // Ten seconds of perfect silence means it's muted by the lid or gone. Try another.
            dead = piece.isDead ? dead + 1 : 0
            if dead >= 40 {
                deadMicrophones.insert(choice.id)
                break
            }
            heard += 1
            if heard == 120 { backoff.succeeded() }
            try await hear(piece, run: current)
        }
        try check(current)
        throw FridayError.noMicrophone
    }

    private func check(_ current: Int) throws { if current != run || Task.isCancelled { throw CancellationError() } }

    private func makeSpare() async {
        guard spare == nil, let speech, let new = try? WakeTranscript(locale: speech.locale, format: speech.format) else { return }
        spare = new
        await new.prepare()
    }

    private func hear(_ piece: WakePiece, run current: Int) async throws {
        memory.update(speaking: spokenText(), seconds: WakeGate.chunkSeconds)
        let probability = try await speechProbability(piece)
        try check(current)
        let decision = gate.step(speech: probability, level: piece.level)

        if case .open(let earlier, let lenient) = decision {
            try openTurn(lenient: lenient)
            recent.suffix(earlier).forEach { transcript?.feed($0) }
        }
        recent = Array((recent + [piece.samples]).suffix(2))
        guard turn != nil, let transcript else { return }

        transcript.feed(piece.samples)
        if probability >= WakeGate.silence { voice += piece.samples }
        if transcript.failed { throw FridayError.speechUnavailable }
        let spoken = memory.sentences
        let step = turn!.heard(
            seconds: WakeGate.chunkSeconds, isSpeech: probability >= WakeGate.speech, transcript: transcript.text, spoken: spoken)
        switch step {
        case .wait: break
        case .settle: await transcript.settle()
        case .hearing(let rest): report(.hearing(rest))
        case .reject: closeTurn()
        case .waking:
            wokenOverFriday = !spoken.isEmpty
            if wokenOverFriday {
                // Too mixed to tell whose voice it is. What comes next is clean, and is checked at the end.
                voice = []
            } else {
                let isOwner = await lock.matches(voice)
                try check(current)
                guard isOwner else { return closeTurn() }
            }
            wasBusy = isBusy()
            report(.waking)
        case .finish: try await finishTurn(overFriday: wokenOverFriday || !spoken.isEmpty, run: current)
        }
    }

    private func speechProbability(_ piece: WakePiece) async throws -> Float {
        guard gate.needsSpeechCheck(level: piece.level) else {
            detectorState = .initial()
            return 0
        }
        guard let detector else { return piece.level > -42 ? 0.9 : 0 }
        let result = try await detector.processStreamingChunk(piece.samples, state: detectorState)
        detectorState = result.state
        return result.probability
    }

    private func openTurn(lenient: Bool) throws {
        guard let speech else { throw FridayError.speechUnavailable }
        let new = try spare ?? WakeTranscript(locale: speech.locale, format: speech.format)
        spare = nil
        new.start()
        transcript = new
        turn = WakeTurn(lenient: lenient)
        voice = recent.last ?? []
        wokenOverFriday = false
        wasBusy = false
    }

    private func closeTurn(cancel: Bool = true) {
        if cancel { transcript?.cancel() }
        transcript = nil
        turn = nil
        voice = []
        wokenOverFriday = false
        gate.closed()
        Task { if status == .listening { await makeSpare() } }
    }

    private func finishTurn(overFriday: Bool, run current: Int) async throws {
        guard let turn, let transcript else { return }
        let text = await transcript.finish()
        try check(current)
        var event = turn.conclude(text, isBusy: wasBusy || isBusy())
        // Asking for quiet always works while Friday talks, because the two voices can't be told apart.
        if event != .ignored, !(event == .stop && overFriday) {
            let isOwner = await lock.matches(voice)
            try check(current)
            if !isOwner { event = .ignored }
        }
        closeTurn(cancel: false)
        if event != .ignored || turn.isAwake { report(event) }
    }

    // MARK: - Watching the Mac

    private func watchTheMac() {
        guard !isWatching else { return }
        isWatching = true
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sleepChanged(true) }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sleepChanged(false) }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkPower() }
        }
        AudioDevices.onChange { [weak self] in Task { @MainActor in self?.devicesChanged() } }
        Task { [weak self] in
            while let self {
                self.checkPower()
                // Recognition or the microphone has hung.
                if self.status == .listening, ContinuousClock.now - self.lastPiece > .seconds(20) { self.restart() }
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(10))
            }
        }
    }

    private func sleepChanged(_ asleep: Bool) {
        isAsleep = asleep
        deadMicrophones = []
        backoff.succeeded()
        update()
    }

    private func devicesChanged() {
        deadMicrophones = []
        guard task != nil else { return }
        // Headphones coming or going often changes nothing here, because it uses the Mac's own microphone.
        if case .waiting = status {
            restart()
        } else if status == .listening, WakeMic.choices().first?.id != microphone {
            restart()
        }
    }

    private func checkPower() {
        let was = power.isSaving
        power.update(lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, battery: Self.battery())
        if power.isSaving != was { update() }
    }

    /// The charge from 0 to 1, or nil when plugged in or there's no battery.
    private static func battery() -> Double? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                details[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                let charge = details[kIOPSCurrentCapacityKey] as? Int, let full = details[kIOPSMaxCapacityKey] as? Int, full > 0
            else { continue }
            return Double(charge) / Double(full)
        }
        return nil
    }

    // MARK: - Learning a voice

    /// Records each sentence and saves the voiceprint. `prompt` shows what to say. Cancel its task to give up.
    func learnVoice(prompt: (String) -> Void) async throws {
        pause()
        defer { resume() }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw FridayError.microphoneDenied }
        guard let choice = WakeMic.choices().first else { throw FridayError.noMicrophone }
        let detector = try await VadManager(config: VadConfig(computeUnits: .cpuOnly))
        let mic = WakeMic()
        defer { mic.stop() }
        try await mic.start(choice.id)
        var pieces = mic.pieces.makeAsyncIterator()

        var enrolment = WakeEnrolment()
        var recordings: [[Float]] = []
        var next = enrolment.next
        while next != .done {
            switch next {
            case .say(let sentence): prompt("Say: “\(sentence)”")
            case .again(let sentence, let reason): prompt("\(reason) Say it again: “\(sentence)”")
            case .done: break
            }
            var state = VadStreamState.initial()
            var recording: [Float] = [], before: [Float] = []
            var speechSeconds = 0.0, quiet = 0, waited = 0
            while recording.isEmpty || quiet < 4 {
                guard let piece = await pieces.next() else {
                    try Task.checkCancellation()
                    throw FridayError.noMicrophone
                }
                let result = try await detector.processStreamingChunk(piece.samples, state: state)
                state = result.state
                let isSpeech = result.probability >= WakeGate.speech
                waited += 1
                if waited > 120 { throw VoiceLearningError.heardNothing }
                if recording.isEmpty, !isSpeech {
                    before = piece.samples
                    continue
                }
                if recording.isEmpty { recording = before }
                recording += piece.samples
                quiet = isSpeech ? 0 : quiet + 1
                if isSpeech { speechSeconds += WakeGate.chunkSeconds }
            }
            let result = enrolment.heard(
                speechSeconds: speechSeconds, level: WakeGate.level(WakeAudio.voice(in: recording)), peak: recording.map(abs).max() ?? 0)
            if result.keep { recordings.append(recording) }
            next = result.next
        }
        try await lock.enrol(from: recordings)
    }
}

enum VoiceLearningError: LocalizedError {
    case heardNothing

    var errorDescription: String? { "I didn't hear a full sentence, so I stopped. Try again when you're ready." }
}
