import Foundation

/// Everything Friday remembers and does on a schedule. The app makes one of these and keeps it.
public final class Routines: Sendable {
    public let memory: MemoryStore
    public let commands: RoutineCommands
    public let timers: TimerService
    public let focus: FocusMode
    public let dayLog: RoutineDayLog
    /// Where the files the user can open and edit are kept.
    public let folder: URL

    let mac: any RoutineMac
    let settings: RoutineSettingsStore
    let suggestions: SuggestionStore
    let witness: MemoryWitness
    let now: @Sendable () -> Date
    let calendar: Calendar
    private let announcer: Announcer
    private let honorific: @Sendable () -> String
    private let isBusy: @Sendable () async -> Bool
    private let upcomingEvents: @Sendable () async -> [RoutineEvent]

    /// - Parameters:
    ///   - honorific: What to call the user this time.
    ///   - isBusy: True while the user or Friday is talking, or Friday is working. Nothing is announced until it's false.
    ///   - upcomingEvents: Events in the next hour. Asked every few minutes.
    ///   - say: Shows and speaks one announcement. Should return when it's finished.
    public init(
        folder: URL, mac: any RoutineMac, calendar: Calendar = .autoupdatingCurrent, now: @escaping @Sendable () -> Date = { Date() },
        honorific: @escaping @Sendable () -> String, isBusy: @escaping @Sendable () async -> Bool,
        upcomingEvents: @escaping @Sendable () async -> [RoutineEvent] = { [] },
        say: @escaping @Sendable (Announcement) async -> Void
    ) {
        self.folder = folder
        self.mac = mac
        self.now = now
        self.calendar = calendar
        self.honorific = honorific
        self.isBusy = isBusy
        self.upcomingEvents = upcomingEvents
        let announcer = Announcer(now: now, isBusy: isBusy, say: say)
        let suggestions = SuggestionStore(folder: folder)
        self.announcer = announcer
        self.suggestions = suggestions
        memory = MemoryStore(folder: folder)
        commands = RoutineCommands(folder: folder)
        settings = RoutineSettingsStore(folder: folder)
        witness = MemoryWitness(now: now)
        dayLog = RoutineDayLog(folder: folder, now: now, calendar: calendar)
        timers = TimerService(folder: folder, now: now, calendar: calendar) { timer in
            await announcer.add(Announcement(.timer, timer.announcement(honorific: honorific(), now: now(), calendar: calendar)))
        }
        focus = FocusMode(
            folder: folder, mac: mac, settings: settings, now: now, honorific: honorific, isBusy: isBusy,
            onStart: { await suggestions.change { $0.record("focus", at: now()) } }, say: { await announcer.add($0) })
    }

    // MARK: - Running

    /// Picks up saved timers and focus mode, then keeps an eye on things until the task is cancelled.
    public func run() async {
        await timers.start()
        await focus.resume()
        await dayLog.tidy()
        var beat = 0
        while !Task.isCancelled {
            await focus.tick()
            await focus.look()
            if beat % 12 == 6 { await suggest() }
            if beat % 36 == 6 { await mentionMeetings() }
            if beat % 720 == 719 { await dayLog.tidy() }
            beat += 1
            try? await Task.sleep(for: .seconds(5))
        }
    }

    // MARK: - Conversation

    public struct Prepared: Equatable, Sendable {
        /// What to send Claude in place of the user's words.
        public var text: String
        /// The model to use, or nil to choose as usual.
        public var tier: ModelTier?
    }

    /// True when this starts a routine or a saved command, even if it also sounds like a goodbye.
    public func claims(_ text: String) async -> Bool {
        if RoutineTrigger.match(text) != nil { return true }
        return await commands.matching(text) != nil
    }

    /// Call this once for everything the user says or types, right before it goes to Claude.
    public func prepare(_ text: String) async -> Prepared {
        await witness.hear(text)
        await dayLog.record(text)
        if let command = await commands.matching(text) {
            _ = await announcer.takePending()
            let time = now()
            await suggestions.change { $0.record(Self.habit(command), at: time) }
            return Prepared(text: RoutinePrompts.command(command, said: text), tier: ModelRouter.tier(for: command.steps))
        }
        switch RoutineTrigger.match(text) {
        case .evening: return Prepared(text: "\(text)\n\n[\(await eveningPrompt())]", tier: .deep)
        case .morning: return Prepared(text: "\(text)\n\n[\(await morningPrompt())]", tier: .deep)
        case .greeting:
            if MorningRules.isDue(await settings.get(), now: now(), calendar: calendar) {
                return Prepared(text: "\(text)\n\n[\(await morningPrompt())]", tier: .deep)
            }
        case nil: break
        }
        guard let pending = await announcer.takePending(), let context = pending.context else { return Prepared(text: text) }
        if let habit = pending.suggestion { await answer(habit, text) }
        return Prepared(text: "[Context: \(context)]\n\n\(text)")
    }

    /// Call this when the user ends the chat without a question. "That's all" to a suggestion means no.
    public func dismissed() async {
        if let habit = await announcer.takePending()?.suggestion { await suggestions.change { $0.decline(habit) } }
    }

    private func answer(_ habit: String, _ text: String) async {
        let words = Phrase.words(in: text)
        let time = now()
        if let first = words.first, ["no", "nope", "nah"].contains(first) || words.starts(with: ["don't"]) || text.lowercased().contains("stop suggesting") {
            await suggestions.change { $0.decline(habit) }
        } else if let first = words.first, habit != "focus", ["yes", "yeah", "yep", "sure", "please", "go", "okay", "ok"].contains(first) {
            await suggestions.change { $0.record(habit, at: time) }
        }
    }

    // MARK: - Morning and evening

    public struct Briefing: Equatable, Sendable {
        public var text: String
        public var isAloud: Bool
    }

    /// The first time the Mac is opened each morning, returns the briefing to run. Nil the rest of the day.
    /// Call `briefingEnded` afterwards.
    public func morningBriefing() async -> Briefing? {
        let time = now(), calendar = calendar
        let isDue = try? await settings.change { settings in
            guard MorningRules.isDue(settings, now: time, calendar: calendar) else { return false }
            MorningRules.begin(&settings, now: time, calendar: calendar)
            return true
        }
        // If it can't be saved, it would start again at every wake.
        guard isDue == true else { return nil }
        let settings = await settings.get()
        return Briefing(text: RoutinePrompts.morning(settings), isAloud: await canSpeakFreely(settings))
    }

    /// A briefing that failed, say because Wi-Fi was slow, can try again at the next wake.
    public func briefingEnded(worked: Bool) async {
        try? await settings.change {
            $0.briefingFailed = !worked
            if worked { $0.askedForDetails = true }
        }
    }

    /// Headphones, or a network the user marked as home.
    private func canSpeakFreely(_ settings: RoutineSettings) async -> Bool {
        if await mac.audioOutput()?.isHeadphones == true { return true }
        guard let home = settings.homeNetwork else { return false }
        return await mac.router() == home
    }

    func morningPrompt() async -> String {
        let time = now(), calendar = calendar
        let before = await settings.get()
        try? await settings.change {
            MorningRules.begin(&$0, now: time, calendar: calendar)
            $0.askedForDetails = true
        }
        return RoutinePrompts.morning(before)
    }

    func eveningPrompt() async -> String {
        let timers = ((try? await timers.all()) ?? []).map { $0.summary(now: now(), calendar: calendar) }
        return RoutinePrompts.evening(log: await dayLog.today(), focusIsOn: await focus.isOn, timers: timers)
    }

    // MARK: - Speaking up

    private static func habit(_ command: RoutineCommand) -> String { "command:\(command.phrase.lowercased())" }

    func suggest() async {
        guard await settings.get().suggestionsOn, await !isBusy(), await !focus.isOn,
            let habit = await suggestions.get().due(at: now(), calendar: calendar)
        else { return }
        let text: String, action: String
        if habit == "focus" {
            text = "You usually start focusing about now, \(honorific()). Shall I set it up?"
            action = "If they say yes, call start_focus, with a length or work only if they give one."
        } else {
            guard let command = ((try? await commands.all()) ?? []).first(where: { Self.habit($0) == habit }) else { return }
            text = "It's about time for \(command.phrase), \(honorific()). Shall I?"
            action = "If they say yes, do what they saved for it: \(command.steps)"
        }
        let time = now()
        await suggestions.change { $0.offered(habit, at: time) }
        await announcer.add(
            Announcement(
                .suggestion, text, context: "you just offered this: \(text) \(action) If they say no, say something short and leave it.", suggestion: habit))
    }

    func mentionMeetings() async {
        guard await settings.get().suggestionsOn else { return }
        let events = await upcomingEvents(), time = now()
        for event in await suggestions.change({ $0.meetingsToMention(events, now: time) }) {
            let minutes = max(1, Int((event.start.timeIntervalSince(time) / 60).rounded()))
            let title = RoutineText.oneLine(event.title).prefix(80)
            await announcer.add(
                Announcement(
                    .meeting, "\(title.isEmpty ? "Your next event" : title) starts in \(minutes == 1 ? "a minute" : "\(minutes) minutes"), \(honorific()).",
                    // Worth knowing during focus mode, but not worth an interruption.
                    isSilent: await focus.isOn))
        }
    }

    // MARK: - Settings

    /// Remembers this network as home, by its router. Reading the Wi-Fi name would need Location access.
    public func markHomeNetwork() async throws {
        guard let router = await mac.router() else {
            throw RoutineError("I can't identify this network. Check that Wi-Fi is on and any VPN is off, then try again. I'll still talk when you're wearing headphones.")
        }
        try await settings.change { $0.homeNetwork = router }
    }

    public func forgetHomeNetwork() async throws { try await settings.change { $0.homeNetwork = nil } }
    public func currentSettings() async -> RoutineSettings { await settings.get() }

    /// The files the user can edit, created if they aren't there yet.
    public func editableFiles() async -> [URL] {
        _ = try? await focus.list()
        return [MemoryStore.fileName, RoutineCommands.fileName, FocusList.fileName].map { folder.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Winding down

    func windDown() async -> String {
        var notes: [String] = []
        switch await mac.isDark() {
        case true?: notes.append("Dark mode was already on.")
        case false?:
            if await mac.setDark(true) {
                try? await settings.change { $0.turnedDark = true }
                notes.append("Dark mode is on.")
            } else { fallthrough }
        case nil:
            notes.append("Dark mode didn't change. Friday needs System Events turned on under System Settings, Privacy & Security, Automation.")
        }
        if await mac.shortcuts().contains(Self.dimShortcut) {
            notes.append(await mac.runShortcut(Self.dimShortcut) ? "The screen is dimmed." : "The screen didn't dim, because the shortcut failed.")
        } else {
            notes.append(
                """
                The screen wasn't dimmed. macOS doesn't let apps do that directly, but a shortcut named exactly "\(Self.dimShortcut)" with one \
                "Set Brightness" action would. Only mention this if the user asks about it.
                """)
        }
        return notes.joined(separator: " ")
    }

    static let dimShortcut = "Friday Dim Screen"

    func undoWindDown() async -> String {
        guard await settings.get().turnedDark else { return "There's nothing to undo." }
        guard await mac.setDark(false) else { return "Light mode didn't come back. The user can change it in System Settings, Appearance." }
        try? await settings.change { $0.turnedDark = false }
        return "Light mode is back. Brightness has to be changed by hand."
    }
}
