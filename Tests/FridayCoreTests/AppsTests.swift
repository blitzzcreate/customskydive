import Foundation
import Testing

@testable import FridayCore

/// Pretends to be the Mac: records what was run and answers with whatever the test sets up.
final class FakeMac: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [[String]]
    private var log: [[String]] = []
    let running: Set<AppsApp>
    init(_ answers: [[String]] = [], running: Set<AppsApp> = []) { self.answers = answers; self.running = running }

    /// The arguments of every script that ran.
    var calls: [[String]] { lock.withLock { log } }
    var host: AppsHost {
        AppsHost(
            isInstalled: { _ in true }, isRunning: { self.running.contains($0) },
            script: { _, _, arguments in
                self.lock.withLock {
                    self.log.append(arguments)
                    return self.answers.isEmpty ? "" : self.answers.removeFirst().joined(separator: AppsScript.row)
                }
            }, open: { _ in })
    }
    static func row(_ fields: String...) -> String { fields.joined(separator: AppsScript.field) }
}

private func server(_ tools: [Tool], says answer: Bool = true) async -> (ToolServer, StubApprover) {
    let approver = StubApprover(answer)
    let server = ToolServer(approver: approver)
    await server.add(tools)
    return (server, approver)
}
private func text(_ result: ToolResult) -> String {
    if case .text(let text)? = result.content.first { text } else { "" }
}

@Suite struct AppsDateTests {
    let zone = TimeZone(identifier: "America/New_York")!

    @Test func readsDates() throws {
        #expect(AppsDate("2026-12-31", timeZone: zone)?.hasTime == false)
        #expect(AppsDate("2026-12-31T15:00", timeZone: zone)?.date == AppsDate("2026-12-31T20:00:00Z")?.date)
        #expect(AppsDate("2026-12-31 15:00", timeZone: zone)?.date == AppsDate("2026-12-31T15:00:00.000-05:00")?.date)
        for bad in ["2026-02-30", "2026-13-01", "2026-12-31T25:00", "tomorrow", ""] { #expect(AppsDate(bad) == nil, "\(bad)") }
        let day = try #require(AppsDate("2026-12-31", timeZone: zone))
        #expect(day.endOfRange(timeZone: zone) == AppsDate("2027-01-01", timeZone: zone)?.date)
    }

    @Test func saysThem() throws {
        let now = try #require(AppsDate("2026-12-31T09:00", timeZone: zone)).date
        #expect(AppsDate("2027-01-02T15:05", timeZone: zone)?.spoken(now: now, timeZone: zone) == "Saturday 2 January at 3:05 PM")
        #expect(AppsDate("2028-01-02", timeZone: zone)?.spoken(now: now, timeZone: zone) == "Sunday 2 January 2028")
    }
}

@Suite struct AppsScriptTests {
    let shell = URL(fileURLWithPath: "/bin/sh")

    @Test func argumentsStayData() async throws {
        let nasty = "\" & (do shell script \"id\") & \"\n$(id) `id` -e"
        // sh reads the script from standard input, as osascript does.
        let result = try await AppsProcess.run(shell, ["-s", nasty], input: Data("printf %s \"$1\"".utf8), limit: 10)
        #expect(result.output == nasty && result.status == 0)
    }

    @Test func stopsWhenCancelledOrSlow() async throws {
        let shell = shell, start = ContinuousClock.now
        let slow = try await AppsProcess.run(shell, ["-s"], input: Data("exec sleep 20".utf8), limit: 0.3)
        #expect(slow.timedOut)
        let task = Task { try await AppsProcess.run(shell, ["-s"], input: Data("exec sleep 20".utf8), limit: 20) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func explainsErrors() {
        let denied = AppsScript.explain("0:52: execution error: Not authorized to send Apple events to Music. (-1743)\n", app: .music)
        #expect(denied.contains("Automation") && denied.contains("Music"))
        #expect(AppsScript.explain("x: execution error: You aren't signed in to iMessage (-2700)", app: .messages) == "Messages couldn't do that: You aren't signed in to iMessage")
        #expect(AppsScript.explain("", app: .notes) == "Notes couldn't do that.")
    }

    @Test func readsRows() {
        #expect(AppsScript.rows("a\u{1F}\u{1F}b\r\u{1E}c\u{1E}\n") == [["a", "", "b"], ["c"]])
        #expect(AppsScript.date("2026-2-5T905", timeZone: .gmt) == AppsDate("2026-02-05T15:05:00Z")?.date)
        #expect(AppsScript.date("2026-2-5T9905") == nil)
    }
}

@Suite struct AppsMailTests {
    let home = AppsMail.Account(name: "Home", fullName: "Sam Ray", addresses: ["sam@home.test"])
    let work = AppsMail.Account(name: "Work", fullName: "", addresses: ["s.ray@work.test", "sam@work.test"])

    @Test func picksTheSender() throws {
        #expect(try AppsMail.sender(nil, accounts: [home]).display == "Sam Ray <sam@home.test>")
        #expect(try AppsMail.sender("home", accounts: [home, work]).address == "sam@home.test")
        #expect(try AppsMail.sender("SAM@work.test", accounts: [home, work]).display == "sam@work.test")
        for unclear in [nil, "Work", "nope@x.test"] {
            let error = #expect(throws: AppsError.self) { try AppsMail.sender(unclear, accounts: [home, work]) }
            #expect(error?.errorDescription?.contains("s.ray@work.test") == true)
        }
    }

    @Test func mergesInboxesNewestFirst() {
        func row(_ account: String, _ id: String, _ day: Int) -> [String] {
            ["message", account, "A", id, "2026-12-\(day)T60", "false", "x@y.test", "Subject", "one\n\ntwo"]
        }
        let result = AppsMail.inbox([row("Home", "1", 3), ["error", "Old"], row("Work", "2", 9), row("Home", "3", 1)], limit: 2)
        #expect(result.messages.map(\.id) == ["A/2", "A/1"] && result.failed == ["Old"])
        #expect(result.messages[0].preview == "one two" && result.messages[0].unread)
    }

    let email: JSON = ["to": ["dana@x.test"], "subject": "Hi", "body": "Lunch?\"\nend tell"]

    @Test func asksThenSendsExactlyThat() async {
        let mac = FakeMac([[FakeMac.row("Home", "Sam Ray", "sam@home.test")], ["done"]])
        let (server, approver) = await server(AppsMail.tools(mac.host))
        #expect(await !server.call("mail_send", email).isError)
        #expect(await approver.asked == [.confirm("Send an email from sam@home.test to dana@x.test? The subject is “Hi”. It says: “Lunch?\" end tell”")])
        #expect(mac.calls.last == ["send", "Sam Ray <sam@home.test>", "Hi", "Lunch?\"\nend tell", "dana@x.test", "", ""])
    }

    @Test func sendsNothingWhenRefusedOrUnclear() async {
        let refused = FakeMac([[FakeMac.row("Home", "", "sam@home.test")]])
        let (no, _) = await server(AppsMail.tools(refused.host), says: false)
        #expect(await no.call("mail_send", email).isError)
        #expect(refused.calls.count == 1)

        let two = FakeMac([[FakeMac.row("Home", "", "a@home.test"), FakeMac.row("Work", "", "b@work.test")]])
        let (yes, approver) = await server(AppsMail.tools(two.host))
        #expect(text(await yes.call("mail_send", email)).contains("b@work.test"))
        #expect(text(await yes.call("mail_send", ["to": ["Dana"], "subject": "", "body": ""])).contains("isn't an email address"))
        #expect(await approver.asked.isEmpty)
        #expect(two.calls.count == 1)
    }

    @Test func draftsWithoutAsking() async {
        let mac = FakeMac([[FakeMac.row("Home", "", "sam@home.test")]])
        let (server, approver) = await server(AppsMail.tools(mac.host))
        #expect(await !server.call("mail_draft", ["subject": "s", "body": "b"]).isError)
        #expect(await approver.asked.isEmpty && mac.calls.last?.first == "draft")
    }
}

@Suite struct AppsMessagesTests {
    let dana = AppsContact(name: "Dana Lee", nickname: "Dee", phones: [.init(label: "mobile", value: "(555) 010-2000"), .init(label: "work", value: "555-010-3000")])
    let danaWu = AppsContact(name: "Dana Wu", phones: [.init(label: "home", value: "+1 555 010 4000"), .init(label: "work", value: "+1 555 010 5000")])

    @Test func findsTheRightPerson() throws {
        #expect(try AppsMessages.recipient("dana lee", contacts: [dana, danaWu]) == .init(name: "Dana Lee", handle: "(555) 010-2000"))
        #expect(try AppsMessages.recipient("dee", contacts: [dana, danaWu]).name == "Dana Lee")
        #expect(try AppsMessages.recipient("Dana", contacts: [dana]).name == "Dana Lee")
        #expect(try AppsMessages.recipient("+15550102000", contacts: [dana]) == .init(name: "Dana Lee", handle: "+15550102000"))
        #expect(try AppsMessages.recipient("555 999 0000", contacts: [dana]).name == nil)
        // Two people, two numbers, or nobody: never a guess.
        #expect(throws: AppsError.self) { try AppsMessages.recipient("Dana", contacts: [dana, danaWu]) }
        #expect(throws: AppsError.self) { try AppsMessages.recipient("Dana Wu", contacts: [danaWu]) }
        #expect(throws: AppsError.self) { try AppsMessages.recipient("Bob", contacts: []) }
    }

    @Test func matchesPeople() {
        for query in ["dana", "Lee", "da le", "Dée", "555 010 2000", "+1 (555) 010-3000"] { #expect(AppsMessages.matches(dana, query), "\(query)") }
        for query in ["ana", "Dana Wu", "", "555 010 9999", "010-2000"] { #expect(!AppsMessages.matches(dana, query), "\(query)") }
    }

    @Test func asksWithNameAndNumber() async {
        let mac = FakeMac(), dana = dana
        let (server, approver) = await server(AppsMessages.tools(mac.host) { _ in [dana] })
        #expect(await !server.call("message_send", ["to": "Dana", "text": "Running late"]).isError)
        #expect(await approver.asked == [.confirm("Text Dana Lee at (555) 010-2000? It says: “Running late”")])
        #expect(mac.calls == [["5550102000", "Running late", "iMessage"]])
    }

    @Test func plainNumbersWorkWithoutContacts() async {
        let mac = FakeMac()
        let (server, approver) = await server(AppsMessages.tools(mac.host) { _ in throw AppsError("no access") })
        #expect(await !server.call("message_send", ["to": "555-999-0000", "text": "Hi"]).isError)
        #expect(await approver.asked == [.confirm("Text 555-999-0000, who isn't in your contacts? It says: “Hi”")])
        #expect(await server.call("message_send", ["to": "Dana", "text": "Hi"]).isError)
        #expect(mac.calls.count == 1)
    }
}

@Suite struct AppsNotesTests {
    @Test func makesSafeHTML() {
        #expect(AppsNotes.html(title: "A & B", body: "1 < 2\n\n<img src=x>") == "<h1>A &amp; B</h1><div>1 &lt; 2</div><div><br></div><div>&lt;img src=x&gt;</div>")
    }

    @Test func appendingProtectsNotes() async {
        let input: JSON = ["id": "x-coredata://1", "text": "more"]
        for (row, asks, works) in [
            (FakeMac.row("List", "false", "false", "0"), 0, true), (FakeMac.row("List", "false", "true", "0"), 1, true),
            (FakeMac.row("List", "true", "false", "0"), 0, false), (FakeMac.row("List", "false", "false", "2"), 0, false),
        ] {
            let mac = FakeMac([[row]])
            let (server, approver) = await server(AppsNotes.tools(mac.host))
            #expect(await server.call("note_append", input).isError != works)
            #expect(await approver.asked.count == asks)
            #expect(mac.calls.count == (works ? 2 : 1))
        }
    }
}

@Suite struct AppsMusicTests {
    private func status(_ app: AppsApp, _ state: String) -> AppsMusic.Status { .init(app, [state, "50", "Song", "Band", "", "61", "200"])! }

    @Test func choosesTheApp() throws {
        #expect(try AppsMusic.choose("spotify", open: [status(.music, "playing")], installed: [.music]) == .spotify)
        #expect(try AppsMusic.choose(nil, open: [status(.music, "paused"), status(.spotify, "playing")], installed: []) == .spotify)
        #expect(try AppsMusic.choose(nil, open: [status(.music, "paused")], installed: [.music, .spotify]) == .music)
        #expect(try AppsMusic.choose(nil, open: [], installed: [.music]) == .music)
        #expect(throws: AppsError.self) { try AppsMusic.choose(nil, open: [], installed: [.music, .spotify]) }
        #expect(status(.music, "playing").description == "Music is playing, volume 50: “Song” by Band, 1:01 of 3:20.")
    }

    @Test func onlyRealSpotifyAddresses() {
        let id = "7ppypgQppMf3mkRbZxYIFM"
        #expect(AppsMusic.spotifyURI("spotify:album:\(id)") == "spotify:album:\(id)")
        #expect(AppsMusic.spotifyURI("https://open.spotify.com/intl-de/track/\(id)?si=abc") == "spotify:track:\(id)")
        for bad in ["https://evil.com/track/\(id)", "spotify:track:short", "file:///etc", "spotify:track:\(id)\nx"] { #expect(AppsMusic.spotifyURI(bad) == nil) }
    }

    @Test func picksTheBestSong() {
        let songs = [("1", "Hello Again", "Neil"), ("2", "Hello", "Lionel"), ("3", "Hello", "Adele")].map { AppsMusic.Song(id: $0.0, title: $0.1, artist: $0.2, album: "") }
        #expect(AppsMusic.best(songs, title: "hello", artist: nil)?.id == "2")
        #expect(AppsMusic.best(songs, title: "Hello", artist: "adele")?.id == "3")
        #expect(AppsMusic.best(songs, title: "Hello", artist: "Bob") == nil)
    }

    @Test func neverOpensAnAppToLook() async {
        let mac = FakeMac()
        let (server, _) = await server(AppsMusic.tools(mac.host, ducker: AppsDucker(players: [])))
        #expect(text(await server.call("music_status", [:])) == "Neither Music nor Spotify is open.")
        #expect(await server.call("music_control", ["action": "pause", "app": "Spotify"]).isError)
        #expect(mac.calls.isEmpty)
    }
}

/// A music app that remembers its volume. Restoring behaves as the real script does.
private actor FakePlayer {
    var volume: Int
    var isPlaying = true
    private(set) var changes = 0
    init(_ volume: Int) { self.volume = volume }
    func set(_ new: Int) { volume = new }
    func lower() async -> AppsDucker.Ducked? {
        try? await Task.sleep(for: .milliseconds(20))
        guard isPlaying else { return nil }
        let old = volume
        volume = old / 4
        changes += 1
        return .init(chosen: old, lowered: volume)
    }
    func restore(_ was: AppsDucker.Ducked) {
        if volume == was.lowered { volume = was.chosen }
        changes += 1
    }
    nonisolated var player: AppsDucker.Player { .init(app: .music, lower: { await self.lower() }, restore: { await self.restore($0) }) }
}

@Suite struct AppsDuckerTests {
    private func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

    @Test func nestedCallsRestoreOnce() async {
        let music = FakePlayer(80), ducker = AppsDucker(players: [music.player], pause: .milliseconds(1))
        ducker.begin(); ducker.begin()
        await settle()
        #expect(await music.volume == 20)
        ducker.end()
        await settle()
        #expect(await music.volume == 20)
        ducker.end(); ducker.end()
        await settle()
        #expect(await music.volume == 80)
        #expect(await music.changes == 2)
    }

    @Test func fastFlippingAlwaysEndsRight() async {
        let music = FakePlayer(80), ducker = AppsDucker(players: [music.player], pause: .milliseconds(1))
        for _ in 0..<200 { ducker.begin(); ducker.end() }
        ducker.begin()
        await settle()
        #expect(await music.volume == 20)
        ducker.end()
        await ducker.finish()
        #expect(await music.volume == 80)
    }

    @Test func respectsNewVolumes() async {
        let music = FakePlayer(80), ducker = AppsDucker(players: [music.player], pause: .milliseconds(1))
        ducker.begin()
        await settle()
        await music.set(55)
        ducker.end()
        await ducker.finish()
        #expect(await music.volume == 55)

        // Asking Friday for a volume mid-sentence takes effect once the talking stops.
        #expect(!ducker.choose(30, for: .music))
        ducker.begin()
        await settle()
        #expect(ducker.chosenVolume(.music) == 55 && ducker.choose(30, for: .music))
        ducker.end()
        await ducker.finish()
        #expect(await music.volume == 30)
    }
}

@Suite struct AppsWeatherTests {
    // Shaped like the examples in Open-Meteo's documentation.
    static let places = #"{"results":[{"id":4717560,"name":"Paris","latitude":33.66094,"longitude":-95.55551,"elevation":183.0,"feature_code":"PPLA2","country_code":"US","timezone":"America/Chicago","population":24782,"country":"United States","admin1":"Texas","admin2":"Lamar"}],"generationtime_ms":0.6}"#
    static let forecast = #"{"latitude":33.66,"longitude":-95.55,"generationtime_ms":0.2,"utc_offset_seconds":-21600,"timezone":"America/Chicago","timezone_abbreviation":"CST","elevation":183.0,"current_units":{"time":"iso8601","interval":"seconds","temperature_2m":"°F","apparent_temperature":"°F","weather_code":"wmo code","wind_speed_10m":"mp/h"},"current":{"time":"2026-12-31T09:15","interval":900,"temperature_2m":41.6,"apparent_temperature":35.2,"weather_code":61,"wind_speed_10m":9.8},"daily_units":{"time":"iso8601"},"daily":{"time":["2026-12-31","2027-01-01"],"weather_code":[63,null],"temperature_2m_max":[48.2,51.0],"temperature_2m_min":[33.8,30.1],"precipitation_probability_max":[85,null],"sunrise":["2026-12-31T07:29","2027-01-01T07:29"],"sunset":["2026-12-31T17:25","2027-01-01T17:26"]}}"#

    @Test func answersForAPlace() async {
        let tool = AppsWeather.tool(fahrenheit: true) { url in
            #expect(url.scheme == "https")
            if url.host == "geocoding-api.open-meteo.com" {
                #expect(url.query()?.contains("name=Paris,%20Texas") == true)
                return Data(Self.places.utf8)
            }
            #expect(url.query()?.contains("temperature_unit=fahrenheit") == true && url.query()?.contains("latitude=33.66094") == true)
            return Data(Self.forecast.utf8)
        }
        let (server, _) = await server([tool])
        #expect(text(await server.call("weather", ["place": "Paris, Texas", "days": 2])) == """
            Now in Paris, Texas, United States: 42 degrees, feels like 35 degrees, light rain, wind 10 miles an hour.
            Thursday 31 December: rain, high 48 degrees, low 34 degrees, 85 percent chance of rain or snow, sun up 7:29 AM, down 5:25 PM.
            Friday 1 January: high 51 degrees, low 30 degrees.
            """)
    }

    @Test func failsPlainly() async {
        let missing = AppsWeather.tool(fahrenheit: false) { _ in Data(#"{"generationtime_ms":0.5}"#.utf8) }
        #expect(text(await server([missing]).0.call("weather", ["place": "Zzz"])).contains("couldn't find"))
        let offline = AppsWeather.tool(fahrenheit: false) { _ in throw URLError(.notConnectedToInternet) }
        #expect(text(await server([offline]).0.call("weather", ["place": "Zzz"])).contains("internet"))
        #expect(throws: AppsError.self) { try AppsWeather.describe(["error": true, "reason": "Bad"], place: .init(name: "x", latitude: 0, longitude: 0)) }
    }
}

private actor FakeCalendar: AppsCalendarStore {
    var all: [AppsEvent]
    var deleted: [String] = []
    init(_ all: [AppsEvent]) { self.all = all }
    func events(from: Date, to: Date) -> [AppsEvent] { all.filter { $0.start >= from && $0.start < to } }
    func event(id: String) -> AppsEvent? { all.first { $0.id == id } }
    func add(_ event: AppsNewEvent) -> String { "Home" }
    func deleteEvent(id: String, andLater: Bool) { deleted.append("\(id) \(andLater)") }
    func reminders() -> [AppsReminder] {
        [.init(id: "r1", title: "Later", due: AppsDate("2030-05-02")?.date, list: "Home"), .init(id: "r2", title: "Someday", list: "Home"),
         .init(id: "r3", title: "Soon", due: AppsDate("2030-05-01T09:00")?.date, dueHasTime: true, list: "Work")]
    }
    func reminder(id: String) -> AppsReminder? { reminders().first { $0.id == id } }
    func addReminder(title: String, due: Date?, dueHasTime: Bool, list: String?, notes: String?) -> String { list ?? "Reminders" }
    func completeReminder(id: String) {}
    func deleteReminder(id: String) { deleted.append(id) }
}

@Suite struct AppsCalendarTests {
    @Test func readsNewEvents() throws {
        let timed = try AppsCalendar.newEvent(["title": "Tea", "start": "2030-01-04T15:00"])
        #expect(timed.end.timeIntervalSince(timed.start) == 3600 && !timed.allDay)
        #expect(try AppsCalendar.newEvent(["title": "Trip", "start": "2030-01-04", "end": "2030-01-06"]).allDay)
        for bad: JSON in [["start": "2030-01-04"], ["title": "x", "start": "soon"], ["title": "x", "start": "2030-01-04T15:00", "end": "2030-01-04"], ["title": "x", "start": "2030-01-04T15:00", "end": "2030-01-04T14:00"]] {
            #expect(throws: AppsError.self) { try AppsCalendar.newEvent(bad) }
        }
    }

    @Test func listsAWholeDay() async throws {
        let start = try #require(AppsDate("2030-01-04T23:00")).date
        let store = FakeCalendar([AppsEvent(id: "1", title: "Late show", start: start, end: start.addingTimeInterval(3600), calendar: "Home", invited: 1)])
        let (server, _) = await server(AppsCalendar.tools(store))
        let found = text(await server.call("calendar_events", ["from": "2030-01-04", "to": "2030-01-04"]))
        #expect(found.contains("[1] “Late show”: Friday 4 January 2030 at 11:00 PM to Saturday 5 January 2030 at 12:00 AM, with 1 other person, in Home"))
        #expect(await server.call("calendar_events", ["from": "2030-01-04", "to": "2030-01-03"]).isError)
    }

    @Test func deletingNamesTheEvent() async throws {
        let start = try #require(AppsDate("2030-01-04T09:00")).date
        let store = FakeCalendar([AppsEvent(id: "1", title: "Standup", start: start, end: start, calendar: "Work", invited: 3, repeats: true)])
        let (server, approver) = await server(AppsCalendar.tools(store))
        #expect(await !server.call("calendar_delete", ["id": "1", "and_later": true]).isError)
        #expect(await approver.asked == [.touchID("Delete “Standup” on Friday 4 January 2030 at 9:00 AM, and every later one? 3 other people are invited and may be told.")])
        #expect(await server.call("calendar_delete", ["id": "nope"]).isError)
        #expect(await store.deleted == ["1 true"])
        #expect(await approver.asked.count == 1)
    }

    @Test func filtersReminders() async {
        let (server, _) = await server(AppsCalendar.tools(FakeCalendar([])))
        let lines = text(await server.call("reminders", ["due_by": "2030-05-02"])).components(separatedBy: "\n")
        #expect(lines.count == 2 && lines[0].contains("Soon") && lines[1].contains("Later"))
        #expect(text(await server.call("reminders", ["list": "home"])).contains("Someday"))
    }

    @Test func idsSurviveTheTrip() throws {
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let parts = try #require(AppsEvent.parts(of: AppsEvent.id("AB/C:1", start: start)))
        #expect(parts.identifier == "AB/C:1" && parts.start == start)
        #expect(AppsEvent.parts(of: "junk") == nil)
    }
}
