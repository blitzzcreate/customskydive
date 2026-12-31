import Foundation
import Testing

@testable import FridayCore

@Suite struct TimerDurationTests {
    @Test(arguments: [
        ("25 minutes", 1500), ("twenty-five minutes", 1500), ("an hour and a half", 5400), ("one and a half hours", 5400),
        ("two and a half hours", 9000), ("half an hour", 1800), ("a quarter of an hour", 900), ("three quarters of an hour", 2700),
        ("1h30m", 5400), ("1 hour 30", 5400), ("90 sec", 90), ("a minute", 60), ("1.5 hours", 5400), ("2 hours, 5 minutes and 10 seconds", 7510),
        ("a couple of minutes", 120), ("an hour and a quarter", 4500), ("one hundred and twenty minutes", 7200), ("two days", 172_800), ("10 minutes.", 600),
        ("a minute and a half", 90), ("1 hour and half a minute", 3630),
    ] as [(String, Double)])
    func reads(_ text: String, _ seconds: Double) { #expect(TimerDuration.parse(text) == seconds) }

    @Test(arguments: ["", "25", "soon", "0 minutes", "minutes", "-", "5 apples", "3 weeks", "9 days", "5 5 minutes", "1e999 hours", "nan minutes"])
    func refuses(_ text: String) { #expect(TimerDuration.parse(text) == nil) }

    @Test func speaks() {
        #expect(TimerDuration.spoken(5400) == "1 hour and 30 minutes")
        #expect(TimerDuration.up(1500) == "Your 25 minutes are up")
        #expect(TimerDuration.up(3600) == "Your hour is up")
        #expect(TimerDuration.up(3661) == "Your 1 hour, 1 minute and 1 second are up")
    }

    @Test(arguments: [
        ("7:30 am", "2027-03-02 07:30"), ("7:30 PM", "2027-03-01 19:30"), ("19:30", "2027-03-01 19:30"), ("12 am", "2027-03-02 00:00"),
        ("12:15 p.m.", "2027-03-01 12:15"), ("noon", "2027-03-01 12:00"), ("tomorrow at 11 am", "2027-03-02 11:00"),
        ("11am tomorrow", "2027-03-02 11:00"), ("2027-04-05 06:00", "2027-04-05 06:00"), ("2027-04-05T06:00", "2027-04-05 06:00"),
        ("at 6 in the morning tomorrow", nil), ("midnight", "2027-03-02 00:00"),
        ("7", nil), ("25:00", nil), ("13 pm", nil), ("7:75 am", nil), ("today 7 am", nil), ("2026-01-01 07:00", nil), ("2027-02-30 07:00", nil), ("later", nil),
    ] as [(String, String?)])
    func readsClockTimes(_ text: String, _ expected: String?) {
        #expect(TimerDuration.clockTime(text, now: at("2027-03-01 09:30"), calendar: london) == expected.map(at))
    }

    @Test func alarmsSurviveClockChanges() {
        // Clocks go from 01:00 to 02:00 on this night, so 01:30 doesn't exist.
        #expect(TimerDuration.clockTime("1:30 am", now: at("2027-03-27 22:00"), calendar: london) == at("2027-03-28 02:00"))
        #expect(TimerDuration.clockTime("7 am", now: at("2027-03-27 22:00"), calendar: london) == at("2027-03-28 07:00"))
    }
}

@Suite struct TimerServiceTests {
    @Test func setsListsAndCancels() async {
        let bench = await Bench()
        #expect(await bench.call("set_timer", ["duration": "25 minutes"]) == "Set. 25 minutes timer, 25 minutes left.")
        #expect(await bench.call("set_timer", ["duration": "10 minutes", "label": "pasta"]).contains("for pasta"))
        #expect(await bench.call("set_timer", ["at": "7 am"]) == "Set. Alarm at 7:00 AM on Tuesday, March 2.")
        bench.clock.advance(60)
        #expect(await bench.call("list_timers").components(separatedBy: "\n").first == "10 minutes timer for pasta, 9 minutes left")
        #expect(await bench.call("cancel_timer").hasPrefix("Which one"))
        #expect(await bench.call("cancel_timer", ["which": "the pasta timer"]).contains("pasta"))
        #expect(await bench.call("cancel_timer", ["which": "7 am"]).contains("Alarm"))
        #expect(await bench.call("cancel_timer") == "Cancelled: 25 minutes timer, 24 minutes left.")
        #expect(await bench.call("cancel_timer") == "There are no timers running.")
        #expect(await bench.call("set_timer", ["duration": "5 minutes", "at": "7 am"]).hasPrefix("Give either"))
    }

    @Test func goesOffByItself() async {
        let bench = await Bench()
        await bench.routines.timers.start()
        #expect(await bench.call("set_timer", ["duration": "1 second"]).hasPrefix("Set"))
        bench.clock.advance(1)
        #expect(await bench.heard.texts(waitingFor: 1) == ["Your second is up, Sir."])
        #expect(await bench.call("list_timers") == "No timers or alarms are set.")
    }

    @Test func survivesARestart() async {
        let folder = TemporaryFolder()
        let first = await Bench(folder: folder)
        _ = await first.call("set_timer", ["duration": "25 minutes"])
        _ = await first.call("set_timer", ["duration": "1 hour", "label": "bread"])
        _ = await first.call("set_timer", ["at": "11 am", "label": "practice"])

        let second = await Bench("2027-03-01 11:00", folder: folder)
        await second.routines.timers.start()
        #expect(
            await second.heard.texts(waitingFor: 3) == [
                "Your 25 minutes were up at 9:55 AM, while I was away, Sir.", "Your bread timer finished at 10:30 AM, while I was away, Sir.",
                "It's 11:00 AM, Sir. Time for practice.",
            ])
        await second.routines.timers.check()
        #expect(await second.heard.items.count == 3)
    }

    @Test func waitsUntilNobodyIsTalking() async {
        let bench = await Bench()
        await bench.heard.set(busy: true)
        _ = await bench.call("set_timer", ["duration": "1 minute"])
        bench.clock.advance(61)
        await bench.routines.timers.start()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await bench.heard.items.isEmpty)
        await bench.heard.set(busy: false)
        #expect(await bench.heard.texts(waitingFor: 1) == ["Your minute is up, Sir."])
    }

    @Test func damagedTimersAreSetAside() async {
        let folder = TemporaryFolder()
        try? folder.write("{not json", "timers.json")
        let bench = await Bench(folder: folder)
        #expect(await bench.call("set_timer", ["duration": "5 minutes"]).hasPrefix("Set"))
        #expect(folder.names.contains { $0.hasPrefix("timers damaged") })
    }
}
