import Foundation

@testable import FridayCore

/// A folder that cleans up after itself.
final class TemporaryFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("friday-\(UUID().uuidString)")
    deinit { try? FileManager.default.removeItem(at: url) }
    func text(_ name: String) -> String { (try? String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func write(_ data: Data, _ name: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try data.write(to: url.appendingPathComponent(name))
    }
    func write(_ text: String, _ name: String) throws { try write(Data(text.utf8), name) }
    var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] }
}

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date {
        get { lock.withLock { date } }
        set { lock.withLock { date = newValue } }
    }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

let london: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/London")!
    calendar.locale = Locale(identifier: "en_GB")
    return calendar
}()

/// "2027-03-01 09:30", in London. That's a Monday.
func at(_ text: String) -> Date {
    let parts = text.split { !$0.isNumber }.compactMap { Int($0) }
    return london.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
}

actor FakeRoutineMac: RoutineMac {
    var apps: [FocusApp] = []
    var stubborn: Set<String> = []
    var tabs: [FocusTab] = []
    var known: Set<String> = []
    var front: FocusSight?
    var dark: Bool? = false
    var output: AudioOutput?
    var address: String?
    var slowToQuit = false
    private(set) var ran: [String] = []
    private(set) var reopened: [String] = []
    private(set) var openedURLs: [String] = []

    func set(_ change: @Sendable (isolated FakeRoutineMac) -> Void) { change(self) }

    func runningApps() -> [FocusApp] { apps }
    func quit(_ targets: [FocusApp]) async -> [FocusApp] {
        if slowToQuit { try? await Task.sleep(for: .seconds(20)) }
        let gone = targets.filter { !stubborn.contains($0.name) }
        apps.removeAll { gone.contains($0) }
        return gone
    }
    func reopen(_ apps: [FocusApp]) { reopened += apps.map(\.name) }
    func chromeTabs() -> [FocusTab] { tabs }
    func closeTabs(_ targets: [FocusTab]) -> [FocusTab] {
        tabs.removeAll { targets.contains($0) }
        return targets
    }
    func openInChrome(_ urls: [String]) { openedURLs += urls }
    func sight() -> FocusSight? { front }
    func shortcuts() -> Set<String> { known }
    func runShortcut(_ name: String) -> Bool {
        ran.append(name)
        return known.contains(name)
    }
    func isDark() -> Bool? { dark }
    func setDark(_ dark: Bool) -> Bool {
        self.dark = dark
        return true
    }
    func audioOutput() -> AudioOutput? { output }
    func router() -> String? { address }
}

actor Heard {
    private(set) var items: [Announcement] = []
    var isBusy = false
    func add(_ item: Announcement) { items.append(item) }
    func set(busy: Bool) { isBusy = busy }
    /// Announcements arrive a moment later, on their own task.
    func texts(waitingFor count: Int = 0) async -> [String] {
        for _ in 0..<100 where items.count < count { try? await Task.sleep(for: .milliseconds(20)) }
        return items.map(\.text)
    }
}

/// A whole set of routines with a fake Mac, clock and user.
struct Bench {
    let folder: TemporaryFolder
    let clock: TestClock
    let mac = FakeRoutineMac()
    let heard = Heard()
    let routines: Routines
    let server: ToolServer
    let approver: StubApprover

    init(_ time: String = "2027-03-01 09:30", folder: TemporaryFolder = TemporaryFolder(), approves: Bool = true, events: [RoutineEvent] = []) async {
        self.folder = folder
        clock = TestClock(at(time))
        approver = StubApprover(approves)
        routines = Routines(
            folder: folder.url, mac: mac, calendar: london, now: { [clock] in clock.now }, honorific: { "Sir" },
            isBusy: { [heard] in await heard.isBusy }, upcomingEvents: { events }, say: { [heard] in await heard.add($0) })
        server = ToolServer(approver: approver)
        await server.add(RoutineTools.all(routines))
    }

    func call(_ name: String, _ input: JSON = [:]) async -> String {
        if case .text(let text)? = await server.call(name, input).content.first { text } else { "" }
    }
}
