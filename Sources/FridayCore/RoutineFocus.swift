import Foundation

/// Focus mode: quiets notifications, closes distractions, and asks about new ones.
public actor FocusMode {
    static let shortcutOn = "Friday Focus On"
    static let shortcutOff = "Friday Focus Off"
    static let setupSteps = """
        macOS doesn't let apps switch Do Not Disturb, but the Shortcuts app can. It takes about a minute, once. \
        1: Open Shortcuts and click the plus button. \
        2: Search for "Set Focus" and add it. It should read "Turn Do Not Disturb On until Turned Off". \
        3: Name it exactly "\(shortcutOn)", then run it once with the play button and allow anything it asks for. \
        4: Make a second one that turns Do Not Disturb off, named exactly "\(shortcutOff)", and run that once too.
        """

    private let mac: any RoutineMac
    private let settings: RoutineSettingsStore
    private let now: @Sendable () -> Date
    private let honorific: @Sendable () -> String
    private let say: @Sendable (Announcement) async -> Void
    private let isBusy: @Sendable () async -> Bool
    private let onStart: @Sendable () async -> Void
    private let sessionFile: RoutineFile
    private let listFile: RoutineFile

    private var session: FocusSession?
    private var watcher = FocusGuard()
    /// True while starting or finishing, when closing apps shouldn't set off nudges.
    private var changing = false

    init(
        folder: URL, mac: any RoutineMac, settings: RoutineSettingsStore, now: @escaping @Sendable () -> Date,
        honorific: @escaping @Sendable () -> String, isBusy: @escaping @Sendable () async -> Bool,
        onStart: @escaping @Sendable () async -> Void, say: @escaping @Sendable (Announcement) async -> Void
    ) {
        self.mac = mac
        self.settings = settings
        self.now = now
        self.honorific = honorific
        self.isBusy = isBusy
        self.onStart = onStart
        self.say = say
        sessionFile = RoutineFile(folder, "focus.json")
        listFile = RoutineFile(folder, FocusList.fileName)
    }

    public var isOn: Bool { session != nil }

    /// Carries on with a session that was running when Friday quit.
    func resume() async {
        session = (try? sessionFile.load(FocusSession?.self)) ?? nil
        await tick()
    }

    // MARK: - Starting and stopping

    /// Returns what happened, for Claude to pass on.
    func start(length: TimeInterval?, goal: String, work: [String]) async throws -> String {
        guard !changing else { throw RoutineError("Focus mode is still changing. Try again in a moment.") }
        let ends = length.map { now().addingTimeInterval($0) }
        let work = work.map { String(RoutineText.oneLine($0).prefix(80)) }
        if var running = session {
            if let ends { running.ends = ends }
            if !goal.isEmpty { running.goal = goal }
            running.work += work
            try save(running)
            return "Focus mode was already on. \(length.map { "It now ends in \(TimerDuration.spoken($0))." } ?? "")"
        }
        changing = true
        defer { changing = false }
        watcher = FocusGuard()
        let list = try list()
        try save(FocusSession(started: now(), ends: ends, goal: String(RoutineText.oneLine(goal).prefix(200)), work: work))
        do {
            var notes = [try await quietNotifications()]
            notes.append(try await closeApps(list, work))
            notes.append(try await closeTabs(list, work))
            await onStart()
            let time = length.map { "It ends in \(TimerDuration.spoken($0))." } ?? "It runs until the user ends it."
            let next = work.isEmpty ? "" : "Now open what they're working on, with your other tools: \(work.joined(separator: ", "))."
            return (["Focus mode is on. \(time)"] + notes + [next]).filter { !$0.isEmpty }.joined(separator: " ")
        } catch {
            // Stopped partway, so put back whatever already changed. A cancelled task can't do that itself.
            _ = await Task { await self.restore() }.value
            throw error
        }
    }

    /// Ends the session and puts everything back.
    func stop() async throws -> String {
        guard let session else { return "Focus mode isn't on." }
        guard !changing else { throw RoutineError("Focus mode is still changing. Try again in a moment.") }
        changing = true
        defer { changing = false }
        let minutes = now().timeIntervalSince(session.started)
        let notes = await restore()
        return (["Focus mode is off after \(TimerDuration.spoken(minutes < 60 ? minutes : (minutes / 60).rounded(.down) * 60))."] + notes)
            .joined(separator: " ")
    }

    @discardableResult
    private func restore() async -> [String] {
        guard let ended = session else { return [] }
        session = nil
        var notes: [String] = []
        if ended.quietedNotifications, await !mac.runShortcut(Self.shortcutOff) {
            notes.append("Do Not Disturb is still on, because the shortcut that turns it off didn't work. The user can turn it off in Control Center.")
        }
        if !ended.closedApps.isEmpty { await mac.reopen(ended.closedApps) }
        if !ended.closedTabs.isEmpty { await mac.openInChrome(ended.closedTabs) }
        if !ended.closedApps.isEmpty || !ended.closedTabs.isEmpty { notes.append("What it closed is open again, in the background.") }
        try? sessionFile.save(FocusSession?.none)
        return notes
    }

    private func quietNotifications() async throws -> String {
        let names = await mac.shortcuts()
        try Task.checkCancellation()
        guard names.contains(Self.shortcutOn), names.contains(Self.shortcutOff) else {
            let explained = await settings.get().explainedFocusSetup
            try? await settings.change { $0.explainedFocusSetup = true }
            return "Do Not Disturb isn't set up, so notifications still come through. "
                + (explained ? "The user already knows, so don't mention it." : "Tell the user once, briefly, and offer to walk them through it. \(Self.setupSteps)")
        }
        guard await mac.runShortcut(Self.shortcutOn) else {
            return "Do Not Disturb didn't turn on. The user should run the \"\(Self.shortcutOn)\" shortcut once in the Shortcuts app and allow what it asks."
        }
        session?.quietedNotifications = true
        try save(session)
        try Task.checkCancellation()
        return "Do Not Disturb is on."
    }

    private func closeApps(_ list: FocusList, _ work: [String]) async throws -> String {
        let targets = await mac.runningApps().filter { list.isDistraction($0, work: work) }
        guard !targets.isEmpty else { return "" }
        let closed = await mac.quit(targets)
        session?.closedApps = closed
        try save(session)
        try Task.checkCancellation()
        let open = targets.filter { !closed.contains($0) }.map(\.name)
        return (closed.isEmpty ? "" : "Closed \(RoutineText.list(closed.map(\.name))). ")
            + (open.isEmpty ? "" : "\(RoutineText.list(open)) didn't close, probably to ask about unsaved work. Leave that to the user.")
    }

    private func closeTabs(_ list: FocusList, _ work: [String]) async throws -> String {
        let tabs = await mac.chromeTabs().filter { list.distractingSite($0.url, work: work) != nil }
        guard !tabs.isEmpty else { return "" }
        let closed = await mac.closeTabs(tabs)
        session?.closedTabs = closed.map(\.url)
        try save(session)
        try Task.checkCancellation()
        let sites = Array(Set(closed.compactMap { list.distractingSite($0.url).map(FocusList.title) })).sorted()
        return closed.isEmpty ? "" : "Closed \(closed.count) Chrome \(closed.count == 1 ? "tab" : "tabs"): \(RoutineText.list(sites))."
    }

    // MARK: - Watching

    /// Checks what's in front. Call this when an app comes forward, and now and then for Chrome.
    public func look() async {
        guard session != nil, !changing, let list = try? list(), let sight = await mac.sight(), await !isBusy(),
            // Anything may have changed while waiting.
            let session, !changing
        else { return }
        let name: String? = if list.isDistraction(sight.app, work: session.work) {
            sight.app.name
        } else {
            sight.url.flatMap { list.distractingSite($0, work: session.work) }.map(FocusList.title)
        }
        guard let line = watcher.see(name, now: now(), honorific: honorific()), let name else { return }
        await say(
            Announcement(
                .nudge, line,
                context: """
                    Focus mode is on and you just asked why they opened \(RoutineText.oneLine(name)). If they give a reason, call \
                    allow_distraction and say something short. If they'd rather get back to work, just encourage them.
                    """))
    }

    func allow(_ name: String?, minutes: Double) throws -> String {
        guard session != nil else { return "Focus mode isn't on." }
        let minutes = min(15, max(1, minutes.rounded()))
        guard let name = watcher.allow(name, until: now().addingTimeInterval(minutes * 60)) else { throw RoutineError("Which app or website?") }
        return "\(name) is allowed for \(TimerDuration.spoken(minutes * 60))."
    }

    /// Ends the session once its time is up.
    func tick() async {
        guard let session, let ends = session.ends, ends <= now(), !changing else { return }
        guard (try? await stop()) != nil else { return }
        let late = now().timeIntervalSince(ends) > 90
        await say(Announcement(.focusEnded, "\(TimerDuration.up(ends.timeIntervalSince(session.started), late: late)), \(honorific()). Focus mode is off."))
    }

    func status() async -> String {
        guard let session else {
            let names = await mac.shortcuts()
            let ready = names.contains(Self.shortcutOn) && names.contains(Self.shortcutOff)
            return "Focus mode is off. " + (ready ? "Do Not Disturb is set up." : "Do Not Disturb isn't set up. \(Self.setupSteps)")
        }
        let left = session.ends.map { "\(TimerDuration.spoken(max(1, $0.timeIntervalSince(now())))) left." } ?? "No end time."
        return "Focus mode is on. \(left) Do Not Disturb is \(session.quietedNotifications ? "on" : "not set up")."
            + (session.goal.isEmpty ? "" : " Goal: \(session.goal).")
    }

    // MARK: - The list

    func list() throws -> FocusList { FocusList(try listText()) }

    private func listText() throws -> String {
        if let text = try listFile.read() { return text }
        try listFile.write(FocusList.standard)
        return FocusList.standard
    }

    func edit(add: Bool, _ item: String, to kind: FocusList.Kind?) throws {
        try listFile.write(FocusList.edit(listText(), add: add, item, to: kind))
    }

    private func save(_ new: FocusSession?) throws {
        session = new
        try sessionFile.save(new)
    }
}
