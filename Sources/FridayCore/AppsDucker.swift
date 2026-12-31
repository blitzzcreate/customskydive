import Foundation

/// Turns music down while someone is talking, then puts it back exactly.
///
/// `begin` and `end` return at once and can overlap. One worker at a time does the real work, always
/// moving toward the latest state, so quick starts and stops can't leave the music quiet.
public final class AppsDucker: @unchecked Sendable {
    /// `chosen` is the volume to go back to, and `lowered` is what the app said after turning it down.
    public struct Ducked: Equatable, Sendable {
        public var chosen: Int, lowered: Int
        public init(chosen: Int, lowered: Int) { self.chosen = chosen; self.lowered = lowered }
    }
    public struct Player: Sendable {
        public var app: AppsApp
        /// Turns it down if it's playing. Returns nil if there was nothing to do. Must never open the app.
        public var lower: @Sendable () async -> Ducked?
        /// Puts the volume back, unless it's no longer at `lowered`.
        public var restore: @Sendable (Ducked) async -> Void
        public init(app: AppsApp, lower: @escaping @Sendable () async -> Ducked?, restore: @escaping @Sendable (Ducked) async -> Void) {
            self.app = app
            self.lower = lower
            self.restore = restore
        }
    }

    private let players: [Player]
    private let pause: Duration
    private let lock = NSLock()
    private var depth = 0
    private var worker: Task<Void, Never>?
    private var isDown = false
    private var ducked: [AppsApp: Ducked] = [:]

    /// - Parameter pause: How long to wait before turning music back up, so a short gap doesn't make it jump.
    public init(players: [Player], pause: Duration = .milliseconds(350)) {
        self.players = players
        self.pause = pause
    }

    public func begin() { change(by: 1) }
    /// Every `begin` needs one `end`. Extra ones do nothing.
    public func end() { change(by: -1) }

    /// Puts everything back now. Wait for this before quitting.
    public func finish() async {
        let worker = lock.withLock { () -> Task<Void, Never>? in
            depth = 0
            startWorker()
            return self.worker
        }
        await worker?.value
    }

    /// The volume the user picked, if this app is turned down right now.
    func chosenVolume(_ app: AppsApp) -> Int? { lock.withLock { ducked[app]?.chosen } }

    /// Changes what a turned-down app goes back to. Returns false if it isn't turned down.
    func choose(_ volume: Int, for app: AppsApp) -> Bool {
        lock.withLock {
            guard ducked[app] != nil else { return false }
            ducked[app]?.chosen = volume
            return true
        }
    }

    private func change(by amount: Int) {
        lock.withLock {
            depth = max(0, depth + amount)
            startWorker()
        }
    }

    /// Call with the lock held.
    private func startWorker() {
        guard worker == nil, (depth > 0) != isDown else { return }
        worker = Task.detached(priority: .userInitiated) { await self.work() }
    }

    private enum Step { case lower, restore, stop }

    private func nextStep() -> Step {
        lock.withLock {
            guard (depth > 0) != isDown else {
                worker = nil
                return .stop
            }
            return depth > 0 ? .lower : .restore
        }
    }

    private func work() async {
        while true {
            switch nextStep() {
            case .stop: return
            case .lower:
                await withTaskGroup(of: (AppsApp, Ducked?).self) { group in
                    for player in players { group.addTask { (player.app, await player.lower()) } }
                    for await (app, result) in group { lock.withLock { ducked[app] = result } }
                }
                lock.withLock { isDown = true }
            case .restore:
                try? await Task.sleep(for: pause)
                guard lock.withLock({ depth == 0 }) else { continue }
                await withTaskGroup(of: Void.self) { group in
                    for player in players {
                        // Taken out first, so a volume chosen from here on goes straight to the app.
                        guard let was = lock.withLock({ ducked.removeValue(forKey: player.app) }) else { continue }
                        group.addTask { await player.restore(was) }
                    }
                }
                lock.withLock { isDown = false }
            }
        }
    }

    // MARK: - Real players

    /// Works with Spotify and Music. Anything that goes wrong just leaves the music alone.
    public static func player(_ app: AppsApp, host: AppsHost) -> Player {
        Player(app: app) {
            guard host.isRunning(app), let row = try? await host.run(app, lowerScript(app), ["25"]).first else { return nil }
            return ducked(row)
        } restore: { was in
            guard host.isRunning(app) else { return }
            _ = try? await host.run(app, restoreScript(app), [String(was.chosen), String(was.lowered)])
        }
    }

    static func ducked(_ row: [String]) -> Ducked? {
        guard row.count == 2, let chosen = Int(row[0]), let lowered = Int(row[1]) else { return nil }
        return Ducked(chosen: chosen, lowered: lowered)
    }

    private static func lowerScript(_ app: AppsApp) -> String {
        AppsScript.helpers + """
            on run argv
                set percent to (item 1 of argv) as integer
                if application id "\(app.bundleID)" is not running then return ""
                tell application id "\(app.bundleID)"
                    if player state is not playing then return ""
                    set oldVolume to sound volume
                    if oldVolume < 4 then return ""
                    set sound volume to (oldVolume * percent) div 100
                    set newVolume to sound volume
                end tell
                return (oldVolume as text) & fieldMark & (newVolume as text)
            end run
            """
    }

    /// Spotify can land one below the number it's given, so a difference of one doesn't count as the
    /// user changing it, and the last step corrects for it.
    private static func restoreScript(_ app: AppsApp) -> String {
        """
        on run argv
            set oldVolume to (item 1 of argv) as integer
            set lowVolume to (item 2 of argv) as integer
            if application id "\(app.bundleID)" is not running then return ""
            tell application id "\(app.bundleID)"
                set nowVolume to sound volume
                if nowVolume > lowVolume + 1 or nowVolume < lowVolume - 1 then return "changed"
                set sound volume to oldVolume
                if oldVolume < 100 and (sound volume) is oldVolume - 1 then set sound volume to oldVolume + 1
            end tell
            return "done"
        end run
        """
    }
}
