import AppKit
import FridayCore

/// Keeps the routines running, and starts the morning briefing when the Mac is first opened.
/// The controller makes one, adds `tools` to its tool server, and calls `start()` once it's ready.
@MainActor
final class RoutineServices: NSObject {
    let routines: Routines
    var tools: [Tool] { RoutineTools.all(routines) }

    private let isBusy: @Sendable () async -> Bool
    private let brief: @Sendable (Routines.Briefing) async -> Bool
    private let monitor: FocusMonitor
    private var running: Task<Void, Never>?
    private var opening: Task<Void, Never>?

    /// - Parameters:
    ///   - isBusy: True while anyone is talking or Friday is working.
    ///   - upcomingEvents: Calendar events in the next hour.
    ///   - say: Shows and speaks an announcement, and returns when it's done.
    ///   - brief: Runs the morning briefing through Claude. Returns false if it didn't work.
    init(
        isBusy: @escaping @Sendable () async -> Bool,
        upcomingEvents: @escaping @Sendable () async -> [RoutineEvent] = { [] },
        say: @escaping @Sendable (Announcement) async -> Void,
        brief: @escaping @Sendable (Routines.Briefing) async -> Bool
    ) {
        let routines = Routines(
            folder: URL.applicationSupportDirectory.appending(path: "Friday"), mac: MacRoutines(), honorific: { RoutineServices.honorific() },
            isBusy: isBusy, upcomingEvents: upcomingEvents, say: say)
        self.routines = routines
        self.isBusy = isBusy
        self.brief = brief
        monitor = FocusMonitor(routines.focus)
        super.init()
    }

    nonisolated private static func honorific() -> String {
        var generator = SystemRandomNumberGenerator()
        let name = UserDefaults.standard.string(forKey: "firstName") ?? NSFullUserName().split(separator: " ").first.map(String.init)
        return Persona.honorific(firstName: name, using: &generator)
    }

    func start() {
        guard running == nil else { return }
        let routines = routines
        running = Task { await routines.run() }
        let center = NSWorkspace.shared.notificationCenter
        // The screen waking means someone is there. The Mac itself also wakes for updates in the night.
        center.addObserver(self, selector: #selector(macOpened), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(macOpened), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(macClosed), name: NSWorkspace.screensDidSleepNotification, object: nil)
        macOpened()
    }

    /// Opens the folder with the files the user can edit.
    func showFiles() {
        let routines = routines
        Task {
            let files = await routines.editableFiles()
            if files.isEmpty { NSWorkspace.shared.open(routines.folder) } else { NSWorkspace.shared.activateFileViewerSelecting(files) }
        }
    }

    @objc private func macClosed() { opening?.cancel() }

    @objc private func macOpened() {
        opening?.cancel()
        let routines = routines, isBusy = isBusy, brief = brief
        opening = Task {
            await routines.timers.check()
            do {
                while Self.isLocked { try await Task.sleep(for: .seconds(2)) }
                // Gives Wi-Fi and headphones time to connect.
                try await Task.sleep(for: .seconds(15))
                while await isBusy() { try await Task.sleep(for: .seconds(2)) }
            } catch { return }
            guard let briefing = await routines.morningBriefing() else { return }
            // On its own, so closing the lid partway doesn't count as a failure to try again.
            Task { await routines.briefingEnded(worked: await brief(briefing)) }
        }
    }

    private static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
