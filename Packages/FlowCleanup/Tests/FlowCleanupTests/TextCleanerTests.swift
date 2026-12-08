import XCTest
@testable import FlowCleanup

final class TextCleanerTests: XCTestCase {
    private func clean(_ s: String) -> String { TextCleaner.clean(s) }

    func testFillers() {
        XCTAssertEqual(clean("um so I uh think we should go"), "So I think we should go.")
        XCTAssertEqual(clean("I think, um, we should go."), "I think we should go.")
        XCTAssertEqual(clean("Yes, um."), "Yes.")
        XCTAssertEqual(clean("um uh"), "")
    }

    func testConservativeLikeAndYouKnow() {
        XCTAssertEqual(clean("I like cats"), "I like cats.")
        XCTAssertEqual(clean("It was, like, really good"), "It was really good.")
        XCTAssertEqual(clean("It was, you know, fine"), "It was fine.")
        XCTAssertEqual(clean("Do you know the way"), "Do you know the way.")
        XCTAssertEqual(clean("I mean, it's fine"), "It's fine.")
    }

    func testStuttersAndRepeats() {
        XCTAssertEqual(clean("I I I think so"), "I think so.")
        XCTAssertEqual(clean("the the meeting is at 5"), "The meeting is at 5.")
        XCTAssertEqual(clean("I think I think we're done"), "I think we're done.")
        XCTAssertEqual(clean("th- the plan works"), "The plan works.")
        XCTAssertEqual(clean("she had had enough"), "She had had enough.")
        XCTAssertEqual(clean("call 5 5 5 1234"), "Call 5 5 5 1234.")
    }

    func testSelfCorrections() {
        XCTAssertEqual(clean("meet Monday no wait make that Tuesday"), "Meet Tuesday.")
        XCTAssertEqual(clean("Meet Monday. No, wait, make that Tuesday."), "Meet Tuesday.")
        XCTAssertEqual(clean("let's meet at 5 no wait at 6"), "Let's meet at 6.")
        XCTAssertEqual(clean("Two coffees, make that three."), "Three coffees.")
        XCTAssertEqual(clean("Send it to John, sorry, Mary."), "Send it to Mary.")
        XCTAssertEqual(clean("It's big, I mean huge"), "It's huge.")
    }

    func testScratchThat() {
        XCTAssertEqual(clean("buy milk. scratch that. buy eggs"), "Buy eggs.")
        XCTAssertEqual(clean("Hello there. Send it to Bob scratch that"), "Hello there.")
        XCTAssertEqual(clean("buy milk and bread scratch that buy eggs"), "Buy eggs.")
    }

    func testCorrectionMarkersLeftAloneInNormalSpeech() {
        XCTAssertEqual(clean("I'm sorry, I can't make it."), "I'm sorry, I can't make it.")
        XCTAssertEqual(clean("Sorry, I'm late."), "Sorry, I'm late.")
        XCTAssertEqual(clean("That's what I mean"), "That's what I mean.")
        XCTAssertEqual(clean("I'll make that cake tomorrow"), "I'll make that cake tomorrow.")
        XCTAssertEqual(clean("I actually no longer go there"), "I actually no longer go there.")
    }

    func testSpokenPunctuation() {
        XCTAssertEqual(clean("hello comma how are you question mark"), "Hello, how are you?")
        XCTAssertEqual(clean("first line new line second line"), "First line\nSecond line.")
        XCTAssertEqual(clean("that's it period"), "That's it.")
        XCTAssertEqual(clean("the period of time"), "The period of time.")
        XCTAssertEqual(TextCleaner.clean("hello comma world", options: CleanupOptions(spokenPunctuation: false)), "Hello comma world.")
    }

    func testCapitalizationAndSpacing() {
        XCTAssertEqual(clean("i'm here. are you there"), "I'm here. Are you there.")
        XCTAssertEqual(clean("  hello   ,  world  "), "Hello, world.")
        XCTAssertEqual(clean("wait,"), "Wait.")
        XCTAssertEqual(clean(""), "")
    }

    func testPolishValidator() {
        let original = "Meet Tuesday at 3."
        XCTAssertEqual(PolishValidator.accept("\"Meet Tuesday at 3.\"", original: original), "Meet Tuesday at 3.")
        XCTAssertNil(PolishValidator.accept("Sure! Here is the cleaned text: Meet Tuesday at 3.", original: original))
        XCTAssertNil(PolishValidator.accept("", original: original))
        XCTAssertNil(PolishValidator.accept("Meet Tuesday at 3 in the big conference room with everyone from the sales team.", original: original))
        XCTAssertNil(PolishValidator.accept("Hi.", original: "This is a much longer sentence with many words in it."))
    }
}
