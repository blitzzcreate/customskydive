import AppKit
import FridayCore
import Observation

/// Runs the conversation: listen, think, speak, then listen for a follow-up.
@MainActor @Observable
final class FridayController {
    private(set) var state = OrbState.loading {
        didSet { duckMusic(state == .listening || state == .speaking || state == .needsApproval) }
    }
    private(set) var level = 0.0
    private(set) var bubble = ""
    private(set) var bubbleIsUser = false
    private(set) var isTyping = false
    /// A setup button under the bubble, such as "Sign In to Claude".
    private(set) var buttonTitle: String?
    /// Something risky that's waiting for a yes or no.
    private(set) var approval: ApprovalQuestion?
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
    /// The wake phrase listens again as soon as nothing else has the microphone.
    @ObservationIgnored private var session: ListeningSession? { didSet { if session == nil { wake.resume() } } }
    /// Runs timers, focus mode, briefings and suggestions, and remembers things.
    @ObservationIgnored private(set) lazy var services = RoutineServices(
        isBusy: { [weak self] in await self?.isOccupied ?? true },
        upcomingEvents: { await UpcomingEvents.nextHour() },
        say: { [weak self] in await self?.announce($0) },
        brief: { [weak self] in await self?.giveBriefing($0) ?? false })
    /// The next message starts a new conversation, so it brings the saved notes along.
    @ObservationIgnored private var isNewConversation = true
    @ObservationIgnored private var isFollowUp = false
    @ObservationIgnored private var isMusicDucked = false
    @ObservationIgnored private var learning: Task<Void, Never>?
    @ObservationIgnored let voiceLock = VoiceLock()
    @ObservationIgnored lazy var wake = WakeListener(lock: voiceLock)
    @ObservationIgnored private var speaker: Speaker?
    @ObservationIgnored private var pressedAt: ContinuousClock.Instant?
    @ObservationIgnored private var hideBubble: Task<Void, Never>?
    @ObservationIgnored private var pendingWarning: String?
    @ObservationIgnored private let tools = ToolServer(approver: ControllerApprover())
    @ObservationIgnored private let overlay = TeachOverlay()
    @ObservationIgnored private var approvalAnswered: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var buttonAction: (() async -> Void)?
    @ObservationIgnored private var buttonPressed: CheckedContinuation<Void, Never>?

    private static let shortestHold = Duration.seconds(0.25)
    private static let pauseThatEndsATurn = Duration.seconds(1.4)
    private static let quietThatEndsAChat = Duration.seconds(60)

    init() {
        let defaults = UserDefaults.standard
        voice = defaults.string(forKey: "voice").flatMap(FridayVoice.init) ?? .fable
        speaksAloud = !defaults.bool(forKey: "muted")
        firstName = defaults.string(forKey: "firstName")
            ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        ControllerApprover.controller = self
        player = Player { [weak self] level in Task { @MainActor in self?.receive(level: level, from: .speaking) } }
        hotkeys.onPress = { [weak self] in self?.keyPressed() }
        hotkeys.onRelease = { [weak self] in self?.keyReleased() }
        hotkeys.onCancel = { [weak self] in if self?.pressedAt != nil { self?.stopEverything() } }
        hotkeys.onEscape = { [weak self] in self?.escape() }
    }

    // MARK: - Starting up

    func start() async {
        let path = Bundle.main.bundlePath
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            state = .error
            show("Please quit me from the menu bar, drag me into your Applications folder, then open me from there.")
            return
        }
        var problems: [String] = []
        let screen = MacScreen()
        let marks = TeachOverlay.tools(
            overlay: overlay, resolveElement: { try await screen.frame(of: $0) },
            resolveImageRect: { try await screen.frame(ofPicture: $0) })
        await tools.add(MacTools.all(screen: screen) + AppTools.all() + services.tools + marks)
        if let problem = await connectClaude() { problems.append(problem) }
        show("Getting ready. The first time takes a few minutes while my voice downloads.")
        do {
            try await listener.prepare()
            wake.isBusy = { [weak self] in self?.state.isBusy ?? false }
            wake.spokenText = { [weak self] in self?.speaker?.current }
            wake.onEvent = { [weak self] in self?.heard($0) }
        } catch { problems.append(error.localizedDescription) }
        if let problem = await loadVoice(announce: false) { problems.append(problem) }

        if problems.isEmpty {
            state = .idle
            wake.start()
            services.start()
            await waitForHotkeyPermission()
            if state == .idle { show(readyMessage(), hideAfter: 12) }
        } else {
            state = .error
            show(problems.joined(separator: "\n\n"))
            await waitForHotkeyPermission()
        }
    }

    private func readyMessage() -> String {
        let defaults = UserDefaults.standard
        guard wake.isEnabled, !defaults.bool(forKey: "explainedWake") else { return "Ready. Hold Right Option and talk." }
        defaults.set(true, forKey: "explainedWake")
        return "Ready. Hold Right Option, or just say \"Okay Friday\". To hear that, I keep the microphone on, but the audio never leaves this Mac. You can turn it off, or teach me your voice, from my menu bar icon."
    }

    /// Finds Claude Code, offering to install it and sign in if needed.
    private func connectClaude() async -> String? {
        var found = await Self.findClaude()
        var trouble = ""
        while found == nil {
            await waitForButton("Install Claude Code", "\(trouble)I think using Claude Code, which isn't on this Mac yet. It's Anthropic's own app, and I can install it for you.")
            show("Installing Claude Code. This can take a few minutes…")
            _ = await ClaudeSetup.install()
            found = await Self.findClaude()
            trouble = "That didn't work. Check your internet connection and try again.\n\n"
        }
        guard let found else { return nil }
        trouble = ""
        while await !ClaudeSetup.isSignedIn(executable: found.executable, environment: found.environment) {
            await waitForButton("Sign In to Claude", "\(trouble)Sign in with your Claude plan and I'm all yours. This opens your browser, and I never see your password.")
            show("Finish signing in with your browser. I'll wait here.")
            _ = await ClaudeSetup.signIn(executable: found.executable, environment: found.environment)
            trouble = "I'm still not signed in. Let's try again.\n\n"
        }
        let workspace = URL.applicationSupportDirectory.appending(path: "Friday/workspace")
        let brain = ClaudeBrain(
            executable: found.executable, environment: found.environment, workspace: workspace,
            toolConfiguration: startBridge(),
            connectorRisk: { ConnectorPolicy.risk(tool: $0, input: $1) }, approver: ControllerApprover())
        self.brain = brain
        do { try await brain.start() } catch { return error.localizedDescription }
        return nil
    }

    /// Lets Claude reach Friday's tools. If it fails, Friday can still talk.
    private func startBridge() -> String? {
        let folder = URL.applicationSupportDirectory.appending(path: "Friday")
        let path = folder.appending(path: "bridge.sock").path(percentEncoded: false)
        let token = UUID().uuidString
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ToolBridge.listen(path: path, token: token, server: tools)
        } catch { return nil }
        guard let executable = Bundle.main.executablePath else { return nil }
        return ToolBridge.configuration(executable: executable, path: path, token: token)
    }

    private static func findClaude() async -> (executable: URL, environment: [String: String])? {
        await Task.detached { ClaudeLocator.find() }.value
    }

    private func waitForButton(_ title: String, _ message: String) async {
        show(message)
        buttonTitle = title
        await withCheckedContinuation { buttonPressed = $0 }
    }

    func pressButton() {
        buttonTitle = nil
        if let action = buttonAction {
            buttonAction = nil
            Task { await action() }
        }
        buttonPressed?.resume()
        buttonPressed = nil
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
        if !Hotkeys.isAllowed(askUser: false) {
            show("I need permission to control apps and use Right Option. If my switch is already on, it's for an older copy of me. Click below, then turn me on under \(MacPermissions.Kind.accessibility.title).")
            buttonTitle = "Set Up Permission"
            buttonAction = { [weak self] in
                await MacPermissions.Kind.accessibility.forgetOldCopy()
                _ = Hotkeys.isAllowed(askUser: true)
                MacPermissions.Kind.accessibility.openSettings()
                self?.show("Turn on Friday in the list, and I'll notice by myself.")
            }
            while !Hotkeys.isAllowed(askUser: false) { try? await Task.sleep(for: .seconds(1)) }
            buttonTitle = nil
            buttonAction = nil
            show("Thank you. I can control apps now.", hideAfter: 5)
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
        wake.cancelTurn()
        if state.isBusy {
            stopEverything(chime: true)
        } else if state != .loading {
            beginListening(handsFree: true)
        }
    }

    func escape() {
        wake.cancelTurn()
        if isTyping { closeTyping() }
        if state.isBusy { stopEverything(chime: true) }
    }

    func beginTyping() {
        guard state != .loading else { return }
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
        isNewConversation = true
        Task {
            await brain?.reset()
            try? await brain?.start()
        }
        show("Starting fresh.", hideAfter: 3)
    }

    private func stopEverything(chime: Bool = false) {
        turn += 1
        answerApproval(false)
        learning?.cancel()
        learning = nil
        overlay.clear()
        let tools = tools
        Task { await tools.cancelAll() }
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

    // MARK: - Wake phrase

    private func heard(_ event: WakeEvent) {
        switch event {
        case .waking:
            // While Friday works, wait to hear what's wanted before dropping the task.
            if state != .thinking, state != .needsApproval {
                stopEverything()
                state = .listening
                show("")
            }
            player.chime(.wake)
        case .hearing(let text): if state == .listening { show(text, isUser: true) }
        case .wake(let rest):
            stopEverything()
            guard !rest.isEmpty else { return beginListening(handsFree: true, chime: false) }
            turn += 1
            let current = turn
            show(rest, isUser: true)
            Task { await answer(rest, aloud: speaksAloud, turn: current) }
        case .goodNight:
            stopEverything()
            turn += 1
            let current = turn
            Task { await answer("Good night, Friday.", aloud: speaksAloud, turn: current) }
        case .stop: stopEverything(chime: true)
        case .ignored:
            if state == .listening {
                stopEverything()
                show("")
            }
        }
    }

    func learnVoice() {
        guard state != .loading else { return }
        stopEverything()
        state = .listening
        turn += 1
        let current = turn
        learning = Task {
            do {
                try await wake.learnVoice { show($0) }
                guard current == turn else { return }
                state = .idle
                show("Got it. When you're hands-free, I'll only answer to you.", hideAfter: 6)
            } catch { if current == turn { fail(error.localizedDescription) } }
        }
    }

    func forgetVoice() {
        do {
            try voiceLock.delete()
            show("I've forgotten your voice, so I'll answer anyone.", hideAfter: 6)
        } catch { show("I couldn't delete your voiceprint. \(error.localizedDescription)", hideAfter: 10) }
    }

    // MARK: - Listening

    private func beginListening(handsFree: Bool, chime: Bool = true) {
        guard state != .loading else {
            show("One moment, I'm still getting ready.")
            return
        }
        wake.pause()
        turn += 1
        let current = turn
        isFollowUp = false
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
                    return await finishListening(handsFree: true, turn: current)
                }
                if session.transcript.isEmpty, now - started > Self.quietThatEndsAChat { return stopEverything(chime: true) }
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    private func finishListening(handsFree: Bool = false, turn current: Int) async {
        // The mic may still be starting if the key was released quickly.
        for _ in 0..<40 where session == nil && current == turn { try? await Task.sleep(for: .milliseconds(50)) }
        guard current == turn, let session else { return }
        state = .thinking
        level = 0
        let text = await session.finish()
        guard current == turn else { return }
        // Holding the key takes hands on the Mac, so only hands-free talk is checked.
        let isUser = handsFree ? await voiceLock.matches(session.voice.samples) : true
        guard current == turn else { return }
        self.session = nil
        if !isUser {
            beginListening(handsFree: true, chime: false)
        } else if text.isEmpty {
            state = .idle
            show("I didn't catch that.", hideAfter: 3)
        } else if Phrase.isDismissal(text), await !services.routines.claims(text) {
            await services.routines.dismissed()
            if current == turn { stopEverything(chime: true) }
        } else {
            show(text, isUser: true)
            await answer(text, aloud: speaksAloud, turn: current)
        }
    }

    // MARK: - Answering

    private func answer(_ text: String, aloud: Bool, turn current: Int) async {
        guard current == turn else { return }
        state = .thinking
        let prepared = await services.routines.prepare(text)
        await send(prepared.text, tier: prepared.tier ?? ModelRouter.tier(for: text), aloud: aloud, turn: current)
    }

    /// Returns true if Claude answered and nothing interrupted it.
    @discardableResult
    private func send(_ text: String, tier: ModelTier, aloud: Bool, turn current: Int, hideAfter seconds: Double = 20) async -> Bool {
        guard current == turn else { return false }
        guard let brain else {
            fail(BrainError.claudeNotFound.localizedDescription)
            return false
        }
        state = .thinking
        var generator = SystemRandomNumberGenerator()
        var message = Persona.message(text, honorific: Persona.honorific(firstName: firstName, using: &generator))
        if isNewConversation {
            let notes = await services.routines.memory.prompt()
            if !notes.isEmpty { message = notes + "\n\n" + message }
        }
        guard current == turn else { return false }
        let speaker = makeSpeaker(turn: current)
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
            for await event in try await brain.ask(message, tier: tier) {
                guard current == turn else { return false }
                isNewConversation = false
                switch event {
                case .text(let piece): add(chunker.feed(piece))
                case .usingTool(let name):
                    // Say what's already written before the tool starts, or "Click here" would come too late.
                    add(chunker.flush())
                    if name == "WebSearch", !hasSpoken {
                        hasSpoken = true
                        show("Looking that up…")
                        if aloud { speaker.say("One moment, let me look that up.") }
                    }
                case .usage(let plan): if let warning = usage.warning(for: plan) { pendingWarning = warning }
                case .finished(let error):
                    add(chunker.flush())
                    if let error {
                        isNewConversation = true
                        fail(Self.explain(error))
                        return false
                    }
                }
            }
        } catch {
            isNewConversation = true
            if current == turn { fail(Self.explain(error.localizedDescription)) }
            return false
        }
        guard current == turn else { return false }
        if let warning = pendingWarning {
            pendingWarning = nil
            add([warning])
        }
        if aloud {
            do { try await speaker.finish() } catch {
                // The reply is still on screen, so losing the voice isn't fatal.
                guard current == turn else { return false }
            }
        }
        guard current == turn else { return false }
        self.speaker = nil
        level = 0
        if aloud, !reply.isEmpty {
            listenForFollowUp()
        } else {
            state = .idle
            show(bubble, hideAfter: seconds)
        }
        return true
    }

    private func makeSpeaker(turn current: Int) -> Speaker {
        Speaker(synthesizer: synthesizer, player: player, voice: voice) { [weak self] isSpeaking in
            guard let self, self.turn == current, self.approval == nil else { return }
            // Between sentences, Friday may still be working on something.
            if isSpeaking { self.state = .speaking } else if self.state == .speaking { self.state = .thinking }
        }
    }

    /// Keeps the reply on screen until you start talking.
    private func listenForFollowUp() {
        let reply = bubble
        beginListening(handsFree: true, chime: false)
        isFollowUp = true
        show(reply)
    }

    // MARK: - Speaking up first

    /// True while anyone is talking or Friday is working. Waiting quietly for a follow-up doesn't count.
    private var isOccupied: Bool {
        if state == .listening, isFollowUp { return !(session?.transcript.isEmpty ?? true) }
        return state.isBusy || state == .loading || isTyping
    }

    private func announce(_ announcement: Announcement) async {
        stopEverything()
        turn += 1
        let current = turn
        let isAloud = speaksAloud && !announcement.isSilent
        player.chime(.done)
        if isAloud { await speak(announcement.text, turn: current) }
        guard current == turn else { return }
        show(announcement.text, hideAfter: 30)
        if isAloud, announcement.wantsReply { listenForFollowUp() }
    }

    private func giveBriefing(_ briefing: Routines.Briefing) async -> Bool {
        guard !isOccupied else { return false }
        stopEverything()
        turn += 1
        return await send(briefing.text, tier: .deep, aloud: briefing.isAloud && speaksAloud, turn: turn, hideAfter: 180)
    }

    private func speak(_ text: String, turn current: Int) async {
        let speaker = makeSpeaker(turn: current)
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
            return "I've been signed out of Claude. Quit me from the menu bar and open me again, and I'll help you sign back in."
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

    // MARK: - Approvals

    /// Asks out loud and on screen. For small risks a spoken yes is enough; bigger ones need Touch ID.
    func ask(_ risk: Risk) async -> Bool {
        let question: ApprovalQuestion
        switch risk {
        case .confirm(let text): question = ApprovalQuestion(text: text, needsTouchID: false)
        case .touchID(let text): question = ApprovalQuestion(text: text, needsTouchID: true)
        case .none: return true
        case .never: return false
        }
        let current = turn
        let previous = (bubble, bubbleIsUser)
        state = .needsApproval
        approval = question
        overlay.isAskingPermission = true
        show(question.text)

        // Clicking works at any point, even while the question is being read out.
        let voice = Task { await askAloud(question, turn: current) }
        let timeout = Task {
            try await Task.sleep(for: .seconds(90))
            answerApproval(false)
        }
        var approved = await withCheckedContinuation { approvalAnswered = $0 }
        voice.cancel()
        timeout.cancel()
        session?.cancel()
        session = nil
        approval = nil
        overlay.isAskingPermission = false
        level = 0
        if approved, question.needsTouchID { approved = await TouchID.confirm(question.text) }
        guard current == turn else { return false }
        state = .thinking
        show(previous.0, isUser: previous.1)
        return approved
    }

    func answerApproval(_ answer: Bool) {
        approvalAnswered?.resume(returning: answer)
        approvalAnswered = nil
    }

    private func askAloud(_ question: ApprovalQuestion, turn current: Int) async {
        guard let speaker else { return }
        speaker.say(question.needsTouchID ? question.text + " I'll need your fingerprint." : question.text)
        try? await speaker.finish()
        // Touch ID questions are answered by touching the sensor, so go straight to it.
        if question.needsTouchID { return isWaiting(question, current) ? answerApproval(true) : () }
        for attempt in 0..<2 {
            guard isWaiting(question, current), let answer = await listenForAnswer(question, turn: current) else { return }
            if let decision = Answer.parse(answer) { return isWaiting(question, current) ? answerApproval(decision) : () }
            guard isWaiting(question, current) else { return }
            if attempt == 0 {
                show(question.text)
                speaker.say("Is that a yes or a no?")
                try? await speaker.finish()
            }
        }
        // Two unclear answers. The buttons stay up until it times out.
        if isWaiting(question, current) { show(question.text) }
    }

    private func isWaiting(_ question: ApprovalQuestion, _ current: Int) -> Bool {
        current == turn && approval == question && !Task.isCancelled
    }

    /// Returns what was said, or nil after a while of silence.
    private func listenForAnswer(_ question: ApprovalQuestion, turn current: Int) async -> String? {
        wake.pause()
        guard let session = try? await listener.listen(onLevel: { [weak self] level in
            Task { @MainActor in self?.receive(level: level, from: .needsApproval) }
        }) else {
            wake.resume()
            return nil
        }
        guard isWaiting(question, current) else {
            session.cancel()
            if self.session == nil { wake.resume() }
            return nil
        }
        self.session = session
        let started = ContinuousClock.now
        while isWaiting(question, current) {
            let now = ContinuousClock.now
            if !session.transcript.isEmpty, now - session.lastChange > .seconds(1) { break }
            if session.transcript.isEmpty, now - started > .seconds(20) { break }
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard isWaiting(question, current) else { return nil }
        self.session = nil
        let text = await session.finish()
        guard !text.isEmpty else { return nil }
        // Someone else's yes doesn't count.
        return await voiceLock.matches(session.voice.samples) ? text : ""
    }

    // MARK: - Display

    /// Turns music down while either of you is talking.
    private func duckMusic(_ quiet: Bool) {
        guard quiet != isMusicDucked else { return }
        isMusicDucked = quiet
        quiet ? MusicDucker.shared.begin() : MusicDucker.shared.end()
    }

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
