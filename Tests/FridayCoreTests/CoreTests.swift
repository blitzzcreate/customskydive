import Foundation
import Testing

@testable import FridayCore

@Suite struct PhraseTests {
    @Test(arguments: [
        "Okay Friday, that's good.", "That’s enough", "Stop.", "Thanks, Friday!", "That's good, thank you", "Never mind",
        "OK, that'll do", "Good night, Friday.",
    ])
    func endsTheChat(_ text: String) { #expect(Phrase.isDismissal(text)) }

    @Test(arguments: [
        "Stop the timer", "That's good, but what about tomorrow?", "Thank you for what?", "What's good near me", "", "Okay Friday",
        "How do you say thank you in French",
    ])
    func keepsTheChatGoing(_ text: String) { #expect(!Phrase.isDismissal(text)) }
}

@Suite struct ChunkerTests {
    func split(_ text: String, size: Int) -> [String] {
        var chunker = SentenceChunker(), result: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            result += chunker.feed(String(rest.prefix(size)))
            rest = rest.dropFirst(size)
        }
        return result + chunker.flush()
    }

    @Test(arguments: [1, 3, 7, 500])
    func splitsTheSameHoweverTextArrives(_ size: Int) {
        let text = "Good evening, Sir. Dr. Smith paid $3.50 for it! \"Really?\" Yes, e.g. on Monday.\nAll done"
        #expect(split(text, size: size) == [
            "Good evening, Sir.", "Dr. Smith paid $3.50 for it!", "\"Really?\"", "Yes, e.g. on Monday.", "All done",
        ])
    }

    @Test func removesThingsThatSoundOdd() {
        #expect(split("**Bold** and `code`. See [the BBC](https://bbc.co.uk/x). 🎉\n- One\n\n", size: 4) == [
            "Bold and code.", "See the BBC.", "One",
        ])
    }

    @Test func speaksTheFirstSentenceEarly() {
        var chunker = SentenceChunker()
        #expect(chunker.feed("It's raining. Take an") == ["It's raining."])
    }
}

@Suite struct RouterTests {
    @Test(arguments: ["What time is it?", "Who won the game last night?", "Tell me a joke", "What's the capital of Peru?"])
    func fast(_ text: String) { #expect(ModelRouter.tier(for: text) == .fast) }

    @Test(arguments: ["Explain how photosynthesis works", "Help me plan my week", "Should I take the job?", "Quiz me on World War Two"])
    func deep(_ text: String) { #expect(ModelRouter.tier(for: text) == .deep) }

    @Test func matchesWholeWordsOnly() { #expect(ModelRouter.tier(for: "Which planet is biggest?") == .fast) }
}

@Suite struct PersonaTests {
    @Test func usesAllThreeNames() {
        var generator = SystemRandomNumberGenerator()
        let names = Set((0..<200).map { _ in Persona.honorific(firstName: "Alex", using: &generator) })
        #expect(names == ["Sir", "Boss", "Alex"])
        #expect(["Sir", "Boss"].contains(Persona.honorific(firstName: " ", using: &generator)))
    }

    @Test func addsTheTime() {
        let message = Persona.message("Hi", honorific: "Boss", now: Date(timeIntervalSince1970: 0), timeZone: .gmt)
        #expect(message == "[Context: it is Thursday 1 January 1970, 12:00 AM. Call the user Boss.]\n\nHi")
    }
}

@Suite struct UsageTests {
    @Test func warnsOncePerLevelAndAgainAfterReset() {
        var monitor = UsageMonitor()
        func usage(_ fraction: Double, _ reset: Double = 1) -> PlanUsage {
            PlanUsage(window: "seven_day", fraction: fraction, resetsAt: Date(timeIntervalSince1970: reset))
        }
        #expect(monitor.warning(for: usage(0.5)) == nil)
        #expect(monitor.warning(for: usage(0.81)) == "You've used 81% of your weekly Claude limit.")
        #expect(monitor.warning(for: usage(0.9)) == nil)
        #expect(monitor.warning(for: usage(0.96)) != nil)
        #expect(monitor.warning(for: usage(0.97)) == nil)
        #expect(monitor.warning(for: usage(0.85, 2)) != nil)
    }
}

@Suite struct ProtocolTests {
    func events(_ json: String) -> [BrainEvent] { ClaudeProtocol.events(from: Data(json.utf8)) }

    @Test func readsText() {
        #expect(events(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}}"#) == [.text("Hi")])
        #expect(events(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"x"}}}"#) == [])
    }

    @Test func readsUsageAndErrors() {
        #expect(events(#"{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"seven_day":{"utilization":0.7,"resetsAt":100}}}}"#)
            == [.usage(PlanUsage(window: "seven_day", fraction: 0.7, resetsAt: Date(timeIntervalSince1970: 100)))])
        #expect(events(#"{"type":"result","is_error":true,"result":"Not logged in"}"#) == [.finished(error: "Not logged in")])
        #expect(events(#"{"type":"result","is_error":false}"#) == [.finished(error: nil)])
    }

    @Test func ignoresAnythingUnknown() {
        #expect(events(#"{"type":"something_new"}"#) == [])
        #expect(events("not json") == [])
    }

    @Test func joinsSplitLines() {
        var buffer = LineBuffer()
        #expect(buffer.feed(Data("ab".utf8)).isEmpty)
        #expect(buffer.feed(Data("c\n\nd\ne".utf8)) == [Data("abc".utf8), Data("d".utf8)])
        #expect(buffer.feed(Data("\n".utf8)) == [Data("e".utf8)])
    }
}

@Suite struct ChimeTests {
    @Test(arguments: Chime.allCases)
    func isAudibleAndNeverClips(_ chime: Chime) {
        let samples = chime.samples(sampleRate: 24_000)
        let peak = samples.map(abs).max()!
        #expect(peak > 0.05 && peak < 0.8)
        #expect(abs(samples.last!) < 0.01)
    }
}
