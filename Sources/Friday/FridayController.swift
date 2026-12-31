import AppKit
import FridayCore
import Observation

/// Runs the conversation: listen, think, speak, then listen for a follow-up.
@MainActor @Observable
final class FridayController {
    private(set) var state = OrbState.loading
    private(set) var level = 0.0
    private(set) var bubble = ""
    private(set) var bubbleIsUser = false
    private(set) var isTyping = false
    var draft = ""

    var voice: FridayVoice {
        didSet {
            UserDefaults.standard.set(voice.rawValue, forKey: "voice")
            Task { await loadVoice(announce: true) }
        }
    }
    var speaksAloud: Bool { didSet { UserDefaults.standard.set(!speaksAloud, forKey: "muted") } }
    var firstName: String { didSet { UserDefaults.standard.set(firstName, forKey: "firstName") } }

    @ObservationIgnored private let listener = Listener()
    @ObservationIgnored private let synthesizer = VoiceSynthesizer()
    @ObservationIgnored private let hotkeys = Hotkeys()
    @ObservationIgnored private var player: Player!
    @ObservationIgnored private var brain: ClaudeBrain?
    @ObservationIgnored private var usage = UsageMonitor()

    /// Goes up whenever something new starts or stops, so older work knows to give up.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var session: ListeningSession?
    @ObservationIgnored private var speaker: Speaker?
    @ObservationIgnored private var pressedAt: ContinuousClock.Instant?
    @ObservationIgnored private var hideBubble: Task<Void, Never>?
    @ObservationIgnored private var pendingWarning: String?

    private static let shortestHold = Duration.seconds(0.25)
    private static let pauseThatEndsATurn = Duration.seconds(1.4)
    private static let quietThatEndsAChat = Duration.seconds(60)

    init() {
        let defaults = UserDefaults.standard
        voice = defaults.string(forKey: "voice").flatMap(FridayVoice.init) ?? .fable
        speaksAloud = !defaults.bool(forKey: "muted")
        firstName = defaults.string(forKey: "firstName")
            ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        player = Player { [weak self] level in Task { @MainActor in self?.receive(level: level, from: .speaking) } }
        hotkeys.onPress = { [weak self] in self?.keyPressed() }
        hotkeys.onRelease = { [weak self] in self?.keyReleased() }
        hotkeys.onCancel = { [weak self] in if self?.pressedAt != nil { self?.stopEverything() } }
        hotkeys.onEscape = { [weak self] in self?.escape() }
    }

    // MARK: - Starting up

    func start() async {
        var problems: [String] = []
        show("Getting ready. The first time takes a few minutes while my voice downloads.")

        if let found = await Task.detached(operation: { ClaudeLocator.find() }).value {
            let support = URL.applicationSupportDirectory.appending(path: "Friday/workspace")
            let brain = ClaudeBrain(executable: found.executable, environment: found.environment, workspace: support)
            self.brain = brain
            do { try await brain.start() } catch { problems.append(error.localizedDescription) }
        } else {
            problems.append(BrainError.claudeNotFound.localizedDescription)
        }
        do { try await listener.prepare() } catch { problems.append(error.localizedDescription) }
        if let problem = await loadVoice(announce: false) { problems.append(problem) }

        if problems.isEmpty {
            state = .idle
            await waitForHotkeyPermission()
            show("Ready. Hold Right Option and talk.", hideAfter: 6)
        } else {
            state = .error
            show(problems.joined(separator: "\n\n"))
            await waitForHotkeyPermission()
        }
    }

    @discardableResult
    private func loadVoice(announce: Bool) async -> String? {
        do {
            if announce { show("Loading \(voice.title)…") }
            try await synthesizer.prepare(voice)
            if announce, state == .idle { await sampleVoice() }
            return nil
        } catch {
            let message = "I couldn't load my voice, so I'll reply in text. \(error.localizedDescription)"
            if announce { show(message) }
            return message
        }
    }

    private func sampleVoice() async {
        turn += 1
        await speak("Good evening, Sir. I trust this voice will do.", turn: turn)
    }

    private func waitForHotkeyPermission() async {
        if !Hotkeys.isAllowed(askUser: true) {
            show("To use Right Option, turn on Friday in System Settings > Privacy & Security > Accessibility. Until then, click the orb to talk.")
            while !Hotkeys.isAllowed(askUser: false) { try? await Task.sleep(for: .seconds(1)) }
        }
        hotkeys.start()
    }

    // MARK: - Controls

    private func keyPressed() {
        stopEverything()
        pressedAt = .now
        beginListening(handsFree: false)
    }

    private func keyReleased() {
        guard let pressedAt else { return }
        self.pressedAt = nil
        guard ContinuousClock.now - pressedAt >= Self.shortestHold else { return stopEverything() }
        let current = turn
        Task {
            // Catches the end of the last word.
            try? await Task.sleep(for: .seconds(0.15))
            await finishListening(turn: current)
        }
    }

    func orbClicked() {
        if state.isBusy {
            stopEverything(chime: true)
        } else if state != .loading {
            beginListening(handsFree: true)
        }
    }

    func escape() {
        if isTyping { closeTyping() }
        if state.isBusy { stopEverything(chime: true) }
    }

    func beginTyping() {
        stopEverything()
        bubble = ""
        isTyping = true
    }

    func submitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        closeTyping()
        guard !text.isEmpty else { return }
        turn += 1
        let current = turn
        // Typed questions get typed answers.
        Task { await answer(text, aloud: false, turn: current) }
    }

    private func closeTyping() {
        isTyping = false
        draft = ""
    }

    func forgetConversation() {
        stopEverything()
        Task {
            await brain?.reset()
            try? await brain?.start()
        }
        show("Starting fresh.", hideAfter: 3)
    }

    private func stopEverything(chime: Bool = false) {
        turn += 1
        pressedAt = nil
        session?.cancel()
        session = nil
        speaker?.stop()
        speaker = nil
        let brain = brain
        Task { await brain?.interrupt() }
        if state != .loading { state = .idle }
        level = 0
        if chime {
            player.chime(.done)
            show("", hideAfter: 0)
        }
    }

    // MARK: - Listening

    private func beginListening(handsFree: Bool, chime: Bool = true) {
        guard state != .loading else {
            show("One moment, I'm still getting ready.")
            return
        }
        turn += 1
        let current = turn
        state = .listening
        closeTyping()
        if chime { player.chime(.wake) }
        show("")
        Task {
            do {
                let session = try await listener.listen { [weak self] level in
                    Task { @MainActor in self?.receive(level: level, from: .listening) }
                }
                guard current == turn else { return session.cancel() }
                self.session = session
                await follow(session, handsFree: handsFree, turn: current)
            } catch {
                if current == turn { fail(error.localizedDescription) }
            }
        }
    }

    /// Shows words as they're heard. Hands-free, a pause means you've finished.
    private func follow(_ session: ListeningSession, handsFree: Bool, turn current: Int) async {
        let started = ContinuousClock.now
        while current == turn, state == .listening {
            if !session.transcript.isEmpty { show(session.transcript, isUser: true) }
            if handsFree {
                let now = ContinuousClock.now
                if !session.transcript.isEmpty, now - session.lastChange > Self.pauseThatEndsATurn {
                    return await finishListening(turn: current)
                }
                if session.transcript.isEmpty, now - started > Self.quietThatEndsAChat { return stopEverything(chime: true) }
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    private func finishListening(turn current: Int) async {
        // The mic may still be starting if the key was released quickly.
        for _ in 0..<40 where session == nil && current == turn { try? await Task.sleep(for: .milliseconds(50)) }
        guard current == turn, let session else { return }
        state = .thinking
        level = 0
        let text = await session.finish()
        guard current == turn else { return }
        self.session = nil
        if text.isEmpty {
            state = .idle
            show("I didn't catch that.", hideAfter: 3)
        } else if Phrase.isDismissal(text) {
            stopEverything(chime: true)
        } else {
            show(text, isUser: true)
            await answer(text, aloud: speaksAloud, turn: current)
        }
    }

    // MARK: - Answering

    private func answer(_ text: String, aloud: Bool, turn current: Int) async {
        guard let brain else { return fail(BrainError.claudeNotFound.localizedDescription) }
        state = .thinking
        var generator = SystemRandomNumberGenerator()
        let message = Persona.message(text, honorific: Persona.honorific(firstName: firstName, using: &generator))
        let speaker = Speaker(synthesizer: synthesizer, player: player, voice: voice) { [weak self] in
            if self?.turn == current { self?.state = .speaking }
        }
        if aloud { self.speaker = speaker }
        var chunker = SentenceChunker()
        var reply: [String] = []
        var hasSpoken = false

        func add(_ sentences: [String]) {
            guard !sentences.isEmpty else { return }
            reply += sentences
            hasSpoken = true
            show(reply.joined(separator: " "))
            if aloud { sentences.forEach(speaker.say) }
        }

        do {
            for await event in try await brain.ask(message, tier: ModelRouter.tier(for: text)) {
                guard current == turn else { return }
                switch event {
                case .text(let piece): add(chunker.feed(piece))
                case .searching:
                    if !hasSpoken {
                        hasSpoken = true
                        show("Looking that up…")
                        if aloud { speaker.say("One moment, let me look that up.") }
                    }
                case .usage(let plan): if let warning = usage.warning(for: plan) { pendingWarning = warning }
                case .finished(let error):
                    add(chunker.flush())
                    if let error { return fail(Self.explain(error)) }
                }
            }
        } catch {
            if current == turn { fail(Self.explain(error.localizedDescription)) }
            return
        }
        guard current == turn else { return }
        if let warning = pendingWarning {
            pendingWarning = nil
            add([warning])
        }
        if aloud {
            do { try await speaker.finish() } catch {
                // The reply is still on screen, so losing the voice isn't fatal.
                guard current == turn else { return }
            }
        }
        guard current == turn else { return }
        self.speaker = nil
        level = 0
        if aloud, !reply.isEmpty {
            listenForFollowUp()
        } else {
            state = .idle
            show(bubble, hideAfter: 20)
        }
    }

    /// Keeps the reply on screen until you start talking.
    private func listenForFollowUp() {
        let reply = bubble
        beginListening(handsFree: true, chime: false)
        show(reply)
    }

    private func speak(_ text: String, turn current: Int) async {
        let speaker = Speaker(synthesizer: synthesizer, player: player, voice: voice) { [weak self] in
            if self?.turn == current { self?.state = .speaking }
        }
        self.speaker = speaker
        show(text)
        speaker.say(text)
        try? await speaker.finish()
        guard current == turn else { return }
        self.speaker = nil
        state = .idle
        level = 0
        show(text, hideAfter: 3)
    }

    private static func explain(_ error: String) -> String {
        let lowered = error.lowercased()
        if ["log in", "login", "logged in", "authenticat", "oauth"].contains(where: lowered.contains) {
            return "Claude Code isn't signed in. Open Terminal, run claude, sign in with your Claude plan, then restart me."
        }
        return error
    }

    private func fail(_ message: String) {
        turn += 1
        session?.cancel()
        session = nil
        speaker?.stop()
        speaker = nil
        level = 0
        state = .error
        player.chime(.error)
        show(message, hideAfter: 15)
    }

    // MARK: - Display

    private func receive(level new: Float, from source: OrbState) {
        guard state == source else { return }
        level += (Double(new) - level) * 0.35
    }

    private func show(_ text: String, isUser: Bool = false, hideAfter seconds: Double? = nil) {
        hideBubble?.cancel()
        bubble = text
        bubbleIsUser = isUser
        guard let seconds else { return }
        hideBubble = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { bubble = "" }
        }
    }
}
