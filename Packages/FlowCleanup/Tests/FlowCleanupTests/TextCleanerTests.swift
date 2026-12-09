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
        XCTAssertEqual(clean("Do you know the way"), "Do you know the way?")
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
        XCTAssertEqual(clean("first line new line second line"), "First line\nSecond line")
        XCTAssertEqual(clean("that's it period"), "That's it.")
        XCTAssertEqual(clean("the period of time"), "The period of time.")
        XCTAssertEqual(TextCleaner.clean("hello comma world", options: CleanupOptions(spokenPunctuation: false)), "Hello comma world.")
    }

    func testCapitalizationAndSpacing() {
        XCTAssertEqual(clean("i'm here. are you there"), "I'm here. Are you there?")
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

    // MARK: - v2: bounded corrections (safety net)

    func testCorrectionsNeverDeleteTooMuch() {
        XCTAssertEqual(clean("book a table for four no wait five people at 7"), "Book a table for five people at 7.")
        XCTAssertEqual(clean("Book a table for four, no wait, five people at 7."), "Book a table for five people at 7.")
        XCTAssertEqual(clean("Dinner is in the fridge. Heat it up for 2 minutes, no wait, 3 minutes in the microwave."),
                       "Dinner is in the fridge. Heat it up for 3 minutes in the microwave.")
        XCTAssertEqual(clean("just heat it up for two minutes no wait three minutes in the microwave"),
                       "Just heat it up for three minutes in the microwave.")
        // Nothing lines up and the repair is a new clause: keep everything, drop only the marker.
        XCTAssertEqual(clean("make sure it didn't get lost in your inbox no wait actually i think i sent it to the old address"),
                       "Make sure it didn't get lost in your inbox I think I sent it to the old address.")
    }

    func testScratchThatIsBounded() {
        XCTAssertEqual(clean("thanks for the update i'll review it tomorrow scratch that"), "Thanks for the update.")
        XCTAssertEqual(clean("pick up milk eggs and bread scratch that just milk and eggs"), "Pick up just milk and eggs.")
        XCTAssertEqual(clean("call dave scratch that call sarah"), "Call Sarah.")
        XCTAssertEqual(clean("we start testing next week i also need to schedule a meeting with the design team scratch that i'll just send them an email"),
                       "We start testing next week I'll just send them an email.")
        // Never wipes the whole message, and "scratch that itch" is a verb phrase.
        XCTAssertEqual(clean("buy milk scratch that"), "Buy milk scratch that.")
        XCTAssertEqual(clean("I need to scratch that itch"), "I need to scratch that itch.")
    }

    func testGreetingIsNeverDeleted() {
        XCTAssertEqual(clean("hey mike no wait i mean hi john"), "Hey Mike hi John.")
        XCTAssertEqual(clean("Hi Mike. Scratch that. Hello John."), "Hi Mike. Scratch that. Hello John.") // left for the AI pass
        XCTAssertEqual(clean("hi sarah scratch that"), "Hi Sarah scratch that.")
    }

    func testNumberAndTimeCorrections() {
        XCTAssertEqual(clean("the price is 49 dollars no wait 59 dollars"), "The price is 59 dollars.")
        XCTAssertEqual(clean("The meeting is at 2 PM, sorry, 3 PM."), "The meeting is at 3 PM.")
        XCTAssertEqual(clean("the meeting is at 2 pm sorry 3 pm"), "The meeting is at 3 pm.")
        XCTAssertEqual(clean("my address is 12 oak street no wait 14 oak street"), "My address is 14 oak street.")
        XCTAssertEqual(clean("i think there are about fifty of them actually make that sixty because more signed up"),
                       "I think there are about sixty of them because more signed up.")
        XCTAssertEqual(clean("i'll be there at five i mean five thirty"), "I'll be there at five thirty.")
        XCTAssertEqual(clean("The price is $49, no wait, $59."), "The price is $59.")
    }

    func testMarkersWithoutCommas() {
        XCTAssertEqual(clean("send the report to john actually make that mary"), "Send the report to Mary.")
        XCTAssertEqual(clean("tell the team the deadline is friday sorry thursday"), "Tell the team the deadline is Thursday.")
        XCTAssertEqual(clean("i think we should hire him actually make that i know we should hire him"), "I know we should hire him.")
        XCTAssertEqual(clean("We're flying to Boston, no wait, Chicago, on Friday."), "We're flying to Chicago on Friday.")
        XCTAssertEqual(clean("no wait never mind i'll call you later"), "Never mind I'll call you later.")
    }

    func testMarkerFalsePositivesStayProtected() {
        XCTAssertEqual(clean("i mean it"), "I mean it.")
        XCTAssertEqual(clean("he said sorry and left"), "He said sorry and left.")
        XCTAssertEqual(clean("we were late sorry we got lost"), "We were late sorry we got lost.")
        XCTAssertEqual(clean("let's make that cake on sunday"), "Let's make that cake on Sunday.")
        XCTAssertEqual(clean("there's no wait at the restaurant"), "There's no wait at the restaurant.")
        XCTAssertEqual(clean("I'll actually make that call tomorrow"), "I'll actually make that call tomorrow.")
    }

    // MARK: - v2: lists, paragraphs, formatting

    func testBulletCommands() {
        XCTAssertEqual(clean("things to pack bullet point passport bullet point phone charger new bullet snacks"),
                       "Things to pack:\n- Passport\n- Phone charger\n- Snacks")
        XCTAssertEqual(clean("the bullet point on slide three is wrong"), "The bullet point on slide three is wrong.")
    }

    func testNumberedCommands() {
        XCTAssertEqual(clean("to reset it number one unplug it number two wait thirty seconds number three plug it in"),
                       "To reset it:\n1. Unplug it\n2. Wait thirty seconds\n3. Plug it in")
        XCTAssertEqual(clean("you're my number one fan"), "You're my number one fan.")
    }

    func testNewParagraphAndSignOff() {
        XCTAssertEqual(clean("hi sarah comma new paragraph see you soon period new paragraph best comma new line stephen"),
                       "Hi Sarah,\n\nSee you soon.\n\nBest,\nStephen")
    }

    func testWeekdaysAndMonthsCapitalized() {
        XCTAssertEqual(clean("see you monday in march or may"), "See you Monday in March or may.")
        XCTAssertEqual(clean("we march on december twelfth"), "We march on December twelfth.")
    }

    func testDigitWordsNotCollapsed() {
        XCTAssertEqual(clean("call me at five five five one two three four"), "Call me at five five five one two three four.")
    }

    func testEmailsAndURLs() {
        XCTAssertEqual(clean("my email is john dot smith at gmail dot com"), "My email is john.smith@gmail.com.")
        XCTAssertEqual(clean("send it to sarah at company dot com"), "Send it to sarah@company.com.")
        XCTAssertEqual(clean("go to example dot com slash pricing"), "Go to example.com/pricing.")
        XCTAssertEqual(clean("meet me at the dot com party"), "Meet me at the dot com party.")
        XCTAssertEqual(clean("connect the dots at home"), "Connect the dots at home.")
    }

    func testQuestionsAndCutoffs() {
        XCTAssertEqual(clean("what time is the meeting"), "What time is the meeting?")
        XCTAssertEqual(clean("can can you send me the file"), "Can you send me the file?")
        XCTAssertEqual(clean("what I need is more time"), "What I need is more time.")
        XCTAssertEqual(clean("do the dishes tonight"), "Do the dishes tonight.")
        XCTAssertEqual(clean("i th- i think we should go"), "I think we should go.")
    }

    func testPolishValidatorV2() {
        let raw = "um so book a table for four no wait five people at 7 bullet point bring cake"
        XCTAssertNotNil(PolishValidator.accept("Book a table for five people at 7.\n- Bring cake", original: raw))
        XCTAssertNotNil(PolishValidator.accept("Things to pack:\n- Passport\n- Snacks", original: "things to pack bullet point passport bullet point snacks"))
        // Shortening from a correction is fine.
        XCTAssertNotNil(PolishValidator.accept("Thanks for the update.", original: "thanks for the update i'll review it tomorrow scratch that"))
        // Answering the question instead of cleaning it is not.
        XCTAssertNil(PolishValidator.accept("The meeting is at 3 PM in conference room B.", original: "what time is the meeting"))
        XCTAssertNil(PolishValidator.accept("Sure! Here's the cleaned-up text:\nBook a table.", original: "book a table"))
        XCTAssertNil(PolishValidator.accept("I'm sorry, but I can't help with that.", original: "tell him to get lost"))
        XCTAssertNil(PolishValidator.accept("   ", original: "hello there"))
        // Digits for spoken numbers and an email address are formatting, not new content.
        XCTAssertNotNil(PolishValidator.accept("It costs $25. Email john.smith@gmail.com.", original: "it costs twenty five dollars email john dot smith at gmail dot com"))
    }
}
