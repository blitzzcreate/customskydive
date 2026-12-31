import Foundation
import Testing

@testable import FridayCore

@Suite struct WakePhraseTests {
    @Test func heyWorksToo() {
        #expect(WakePhrase.match("Hey Friday.") == .wake(rest: ""))
        #expect(WakePhrase.match("Hey, Friday, what's the weather?") == .wake(rest: "what's the weather?"))
        #expect(WakePhrase.match("Hey Friday, that's good.") == .stop)
        #expect(WakePhrase.match("Hey, Friday works for me") == .none)
        #expect(WakePhrase.match("Hey, are you free Friday?") == .none)
    }

    @Test(arguments: [
        "Okay Friday", "OK Friday", "okay, Friday.", "O.K. Fri day", "okay fry day", "Ok. Friday!", "Um, okay Friday", "Okay, okay Friday",
        "Oh, okay Friday, please", "O K Friday", "okey friday",
    ])
    func wakes(_ text: String) { #expect(WakePhrase.match(text) == .wake(rest: "")) }

    @Test(arguments: [
        ("Okay Friday, what's the weather?", "what's the weather?"),
        ("OK Friday play some jazz", "play some jazz"),
        ("okay fry day is it raining in London", "is it raining in London"),
        ("Okay Friday. Will Sam be late?", "Will Sam be late?"),
        ("Okay Friday is the meeting still on?", "is the meeting still on?"),
        ("Okay Friday, at five remind me to call Sam", "at five remind me to call Sam"),
        ("Okay Friday can you stop the timer", "can you stop the timer"),
        ("Okay Friday next song", "next song"),
        ("Okay Friday, it's too loud", "it's too loud"),
        ("Okay Friday, open Notes, then Mail", "open Notes, then Mail"),
        ("I'm finished. Okay Friday, email Dana", "email Dana"),
    ])
    func keepsWhatFollows(_ text: String, _ rest: String) { #expect(WakePhrase.match(text) == .wake(rest: rest)) }

    @Test(arguments: [
        "Okay, Friday works for me", "Okay Friday works for me", "okay friday works", "Okay, Friday, works for me.", "is it okay Friday?",
        "Is that okay, Friday?", "see you Friday", "Okay, see you Friday", "Okay, Friday at five", "Okay Friday night then", "Okay, Friday it is.",
        "Okay, Friday sounds good", "Okay, Friday is fine", "Okay, Friday is the deadline", "Okay, Friday. That works.", "Okay Friday or Saturday",
        "Okay Friday would be great", "Okay, Friday then", "Okay Friday, perfect", "Friday", "Okay", "", "Okay, Friday's good for me",
        "Thank God it's Friday", "I'll be okay Friday", "The shop is open Friday, okay?", "Okay, Friday next week", "Okay for a day",
    ])
    func ignoresOrdinaryTalk(_ text: String) { #expect(WakePhrase.match(text) == .none) }

    @Test(arguments: [
        "Good night Friday", "goodnight, Friday.", "Good nite fry day", "Okay Friday, good night", "Okay, good night, Friday", "Good night, Friday, thank you",
        "Good night Friday, see you tomorrow", "Good night Friday, see you in the morning",
    ])
    func hearsGoodNight(_ text: String) { #expect(WakePhrase.match(text) == .goodNight) }

    @Test(arguments: [
        "Good night", "Good night, see you Friday", "Have a good night Friday", "Good night Friday was fun", "It was a good night Friday",
    ])
    func ignoresOtherGoodNights(_ text: String) { #expect(WakePhrase.match(text) == .none) }

    @Test(arguments: ["Okay Friday, that's good", "ok fry day stop", "Friday, stop.", "That's enough, Friday", "Okay Friday, never mind", "Thanks, Friday"])
    func hearsStop(_ text: String) { #expect(WakePhrase.match(text) == .stop) }

    @Test func startsMidTalkOnlyWhenTold() {
        #expect(WakePhrase.match("on the coast okay Friday what's the time") == .none)
        #expect(WakePhrase.match("on the coast okay Friday what's the time", lenient: true) == .wake(rest: "what's the time"))
        #expect(WakePhrase.match("so is it okay Friday", lenient: true) == .none)
    }
}

/// The microphone hears Friday too, so it must not wake or stop itself.
@Suite struct WakeEchoTests {
    @Test(arguments: [
        ("Okay, Friday is when your report is due.", "Okay Friday is when your report is due"),
        ("Say okay Friday and I'll listen.", "say okay friday and I'll listen"),
        ("You can say, okay Friday, that's good.", "you can say okay Friday that's good"),
        ("Good night, Friday said the owl.", "good night Friday"),
    ])
    func ignoresItself(_ spoken: String, _ heard: String) {
        #expect(WakePhrase.match(heard, spoken: [spoken]) == .none)
    }

    @Test func hearsYouOverIt() {
        let spoken = ["The weather in London tomorrow will be wet and windy."]
        #expect(WakePhrase.match("the weather in London okay Friday that's good", spoken: spoken) == .stop)
        #expect(WakePhrase.match("the whether in okay Friday that's good tomorrow will", spoken: spoken) == .stop)
        #expect(WakePhrase.match("London tomorrow will okay Friday play some jazz", spoken: spoken) == .wake(rest: "play some jazz"))
        #expect(WakePhrase.match("the weather in London tomorrow will be wet", spoken: spoken) == .none)
    }

    @Test func aRequestAfterThatsGoodIsStillARequest() {
        #expect(WakePhrase.match("okay Friday that's good but what about Leeds", spoken: ["It's raining in London."])
            == .wake(rest: "that's good but what about Leeds"))
    }

    @Test func remembersRecentSentences() {
        var memory = SpokenMemory()
        memory.update(speaking: "One.", seconds: 1)
        memory.update(speaking: "Two.", seconds: 1)
        #expect(memory.sentences == ["One.", "Two.", "One. Two."])
        memory.update(speaking: nil, seconds: 2.5)
        #expect(memory.sentences == ["Two."])
        memory.update(speaking: nil, seconds: 5)
        #expect(memory.sentences.isEmpty)
    }
}
