import Testing

@testable import FridayCore

@Suite struct AnswerTests {
    @Test(arguments: ["Yes.", "Yeah, go ahead", "Okay Friday, send it", "Yes please", "Sure, do it", "Yes, that's fine"])
    func yes(_ text: String) { #expect(Answer.parse(text) == true) }

    @Test(arguments: ["No", "Nope.", "Don't send it", "Yes, no wait", "Cancel that", "Do not do it", "Never mind"])
    func no(_ text: String) { #expect(Answer.parse(text) == false) }

    @Test(arguments: ["", "Okay", "Yes but change the time", "Who is it going to?", "Send it to Sam instead", "Yesterday"])
    func unclear(_ text: String) { #expect(Answer.parse(text) == nil) }
}
