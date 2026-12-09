import XCTest
@testable import FlowCleanup

/// Golden-v1 cases (flowdictate-evals) that the rules get exactly right since v4: self-corrections, scratch that,
/// numbers and negative controls. Keeps run_all.sh's eval gate honest from inside the package.
final class GoldenRegressionTests: XCTestCase {
    static let cases: [(id: String, raw: String, expected: String)] = [
        ("g001", "let's meet on monday no wait make that tuesday at three", "Let's meet on Tuesday at three."),
        ("g002", "send the report to john actually make that mary", "Send the report to Mary."),
        ("g005", "book a table for four no wait five people at 7", "Book a table for five people at 7."),
        ("g007", "call dave scratch that call sarah and tell her the files are ready", "Call Sarah and tell her the files are ready."),
        ("g009", "meet at the office no wait the cafe on tuesday no wait wednesday", "Meet at the cafe on Wednesday."),
        ("g011", "thanks for the update i'll review it tomorrow scratch that", "Thanks for the update."),
        ("g013", "my address is 12 oak street no wait 14 oak street", "My address is 14 Oak Street."),
        ("g014", "i think we should hire him actually make that i know we should hire him", "I know we should hire him."),
        ("g015", "tell the team the deadline is friday sorry thursday", "Tell the team the deadline is Thursday."),
        ("g022", "i like it", "I like it."),
        ("g023", "i mean it", "I mean it."),
        ("g024", "it looks like rain", "It looks like rain."),
        ("g025", "you know what i mean", "You know what I mean."),
        ("g026", "do you like sushi or do you like pizza", "Do you like sushi or do you like pizza?"),
        ("g028", "he said sorry and left", "He said sorry and left."),
        ("g029", "what time is the meeting", "What time is the meeting?"),
        ("g044", "call me at five five five one two three four", "Call me at 555-1234."),
        ("g046", "it costs twenty five dollars", "It costs $25."),
        ("g063", "Send the report to John, actually make that Mary.", "Send the report to Mary."),
        ("g064", "The meeting is at 2 PM, sorry, 3 PM.", "The meeting is at 3 PM."),
        ("g065", "I'll be there at 5, I mean 5:30.", "I'll be there at 5:30."),
        ("g066", "Book a table for four, no wait, five people at 7.", "Book a table for five people at 7."),
        ("g067", "The price is $49, no wait, $59.", "The price is $59."),
        ("g068", "Tell the team the deadline is Friday, sorry, Thursday.", "Tell the team the deadline is Thursday."),
        ("g069", "Pick up milk, eggs, and bread. Scratch that. Just milk and eggs.", "Just milk and eggs."),
        ("g070", "Thanks for the update. I'll review it tomorrow. Scratch that.", "Thanks for the update."),
        ("g071", "Hi Mike. Just wanted to follow up on the invoice. I sent it on the 3rd and haven't heard back. No wait, actually, I think I sent it to the old address. Let me resend it today.", "Hi Mike. Just wanted to follow up on the invoice. I think I sent it to the old address. Let me resend it today."),
        ("g072", "Dinner is in the fridge. Heat it up for 2 minutes, no wait, 3 minutes in the microwave. Bedtime is 8:30.", "Dinner is in the fridge. Heat it up for 3 minutes in the microwave. Bedtime is 8:30."),
        ("g073", "Let's meet Monday, no, wait, make that Tuesday.", "Let's meet Tuesday."),
        ("g074", "We're flying to Boston, no wait, Chicago, on Friday.", "We're flying to Chicago on Friday."),
        ("g075", "Um, so, like, I think we should go, you know, tomorrow.", "So I think we should go tomorrow."),
        ("g076", "The backend is done. The front end is behind. Jake says Friday, no wait, Monday. Next week we start testing with about 50 beta users. Actually, make that 60.", "The backend is done. The front end is behind. Jake says Monday. Next week we start testing with about 60 beta users."),
        ("g110", "the call is at nine no wait ten", "The call is at ten."),
        ("g112", "i'll see you on wednesday i mean thursday", "I'll see you on Thursday."),
        ("g114", "we need twelve no wait fifteen chairs", "We need fifteen chairs."),
        ("g115", "turn left at the light no sorry right at the light", "Turn right at the light."),
        ("g120", "we're meeting at the library no weight the coffee shop", "We're meeting at the coffee shop."),
        ("g123", "buy two no make that three tickets", "Buy three tickets."),
        ("g124", "the party is on saturday sorry sunday at four", "The party is on Sunday at four."),
        ("g125", "tell her i'll be there by five i mean six", "Tell her I'll be there by six."),
        ("g126", "use the blue folder no the green folder", "Use the green folder."),
        ("g127", "pick me up at the airport no wait the train station at eight", "Pick me up at the train station at eight."),
        ("g129", "it's a two bedroom no wait three bedroom place", "It's a three bedroom place."),
        ("g131", "call me at home no wait on my cell", "Call me on my cell."),
        ("g132", "ship it monday no actually friday", "Ship it Friday."),
        ("g133", "the report is due thursday wait no friday", "The report is due Friday."),
        ("g136", "book the hotel for three nights no wait two nights", "Book the hotel for two nights."),
        ("g137", "Meet me at 4, no wait, 5.", "Meet me at 5."),
        ("g138", "Her name is Katie, I mean Kelly.", "Her name is Kelly."),
        ("g139", "I'll be there Monday, actually, Tuesday.", "I'll be there Tuesday."),
        ("g141", "send the invoice today scratch that send it tomorrow", "Send it tomorrow."),
        ("g142", "we should cancel the trip scratch that let's keep it", "Let's keep it."),
        ("g143", "i'll bring wine scratch that i'll bring dessert", "I'll bring dessert."),
        ("g144", "great job on the presentation scratch that", "Great job on the presentation."),
        ("g145", "i'm running late scratch that i'm almost there", "I'm almost there."),
        ("g146", "first draft is done scratch that second draft is done", "Second draft is done."),
        ("g147", "let's get tacos scratch that let's get sushi", "Let's get sushi."),
        ("g148", "hey can you pick up the kids scratch that i'll do it myself", "I'll do it myself."),
        ("g149", "the meeting is at ten. Scratch that. The meeting is at eleven.", "The meeting is at eleven."),
        ("g150", "Thanks for the offer. I'd love to join. Scratch that. I can't make it this time.", "Thanks for the offer. I can't make it this time."),
        ("g151", "i love the new design scratch that i like the new design", "I like the new design."),
        ("g152", "don't forget the keys scratch that never mind", "Never mind."),
        ("g153", "send the draft to legal scratch that to finance", "Send the draft to finance."),
        ("g188", "it costs fifty dollars", "It costs $50."),
        ("g189", "the meeting is at three pm", "The meeting is at 3 PM."),
        ("g190", "i'll be there at seven thirty", "I'll be there at 7:30."),
        ("g191", "we have twenty percent off", "We have 20% off."),
        ("g192", "the deadline is december first", "The deadline is December 1st."),
        ("g193", "call me at five five five oh one nine nine", "Call me at 555-0199."),
        ("g194", "i need about two hundred copies", "I need about 200 copies."),
        ("g195", "it's a ten minute walk", "It's a ten minute walk."),
        ("g196", "the invoice total is one thousand two hundred dollars", "The invoice total is $1,200."),
        ("g197", "we leave at noon", "We leave at noon."),
        ("g198", "the meeting is at 3:30 pm on thursday", "The meeting is at 3:30 PM on Thursday."),
        ("g199", "the budget is $5,000", "The budget is $5,000."),
        ("g200", "it costs 25 dollars", "It costs $25."),
        ("g201", "i have three kids and two dogs", "I have three kids and two dogs."),
        ("g202", "the event is on march third at nine am", "The event is on March 3rd at 9 AM."),
        ("g203", "it's about a quarter to five", "It's about a quarter to five."),
        ("g207", "it will take two to three weeks", "It will take two to three weeks."),
        ("g270", "I like it.", "I like it."),
        ("g271", "I mean it.", "I mean it."),
        ("g272", "Thanks, I'll see you at 3.", "Thanks, I'll see you at 3."),
        ("g273", "Actually, that's a great idea.", "Actually, that's a great idea."),
        ("g274", "I actually like the old design better.", "I actually like the old design better."),
        ("g275", "Sorry about that.", "Sorry about that."),
        ("g276", "I'm sorry to hear that.", "I'm sorry to hear that."),
        ("g277", "It's like a small mountain.", "It's like a small mountain."),
        ("g278", "I would like to order a coffee.", "I would like to order a coffee."),
        ("g280", "we make that product in house", "We make that product in house."),
        ("g281", "i can make that happen", "I can make that happen."),
        ("g283", "i'll wait outside", "I'll wait outside."),
        ("g284", "please scratch the surface of the data", "Please scratch the surface of the data."),
        ("g285", "the cat will scratch that couch", "The cat will scratch that couch."),
        ("g286", "i mean the world to him", "I mean the world to him."),
        ("g287", "she said no and walked away", "She said no and walked away."),
        ("g288", "what do you mean by that", "What do you mean by that?"),
        ("g289", "he said he was sorry", "He said he was sorry."),
        ("g290", "i like the one on the left", "I like the one on the left."),
    ]

    func testGoldenCases() {
        var failures: [String] = []
        for c in Self.cases {
            let out = TextCleaner.clean(c.raw)
            if out != c.expected { failures.append(c.id + ": " + out + " != " + c.expected) }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testOutputGuard() {
        XCTAssertEqual(OutputGuard.check(raw: "um send it monday", output: "", rules: "Send it Monday."), .rejected("empty"))
        XCTAssertEqual(OutputGuard.check(raw: "we need to finalize pricing get legal sign off and schedule the email", output: "Finalize pricing.", rules: "We need to finalize pricing, get legal sign off and schedule the email."), .rejected("dropped_content"))
        XCTAssertEqual(OutputGuard.check(raw: "what time is it", output: "It is currently three o'clock in the afternoon, and I hope you are having a lovely day today.", rules: "What time is it?"), .rejected("too_long"))
        XCTAssertEqual(OutputGuard.check(raw: "call mom tonight", output: "Phone mother this evening.", rules: "Call mom tonight."), .rejected("novel_words"))
        XCTAssertTrue(OutputGuard.check(raw: "it costs twenty five dollars", output: "It costs $25.", rules: "It costs $25.").isOK)
        XCTAssertTrue(OutputGuard.check(raw: "meet on the third at 3pm", output: "Meet on the 3rd at 3 PM.", rules: "Meet on the third at 3 PM.").isOK)
    }

    func testCleanOutput() {
        XCTAssertEqual(OutputGuard.cleanOutput("Text: Hello there."), "Hello there.")
        XCTAssertEqual(OutputGuard.cleanOutput("\"Hello there.\""), "Hello there.")
        XCTAssertEqual(OutputGuard.cleanOutput("  Hi  "), "Hi")
    }

    func testNumberPatterns() {
        XCTAssertEqual(TextCleaner.clean("call me at five five five oh one nine nine"), "Call me at 555-0199.")
        XCTAssertEqual(TextCleaner.clean("the invoice total is one thousand two hundred dollars"), "The invoice total is $1,200.")
        XCTAssertEqual(TextCleaner.clean("the rent went up by three percent"), "The rent went up by 3%.")
        XCTAssertEqual(TextCleaner.clean("the room is twelve by fourteen feet"), "The room is 12 by 14 feet.")
        XCTAssertEqual(TextCleaner.clean("let's meet at three"), "Let's meet at three.")
        XCTAssertEqual(TextCleaner.clean("i have two kids and one dog"), "I have two kids and one dog.")
        XCTAssertEqual(TextCleaner.clean("one two three four five six seven"), "One two three four five six seven.")
    }

    func testBareNoAndActuallyStayLiteral() {
        XCTAssertEqual(TextCleaner.clean("there is no milk in the fridge"), "There is no milk in the fridge.")
        XCTAssertEqual(TextCleaner.clean("i actually like it"), "I actually like it.")
        XCTAssertEqual(TextCleaner.clean("no problem see you tomorrow"), "No problem see you tomorrow.")
        XCTAssertEqual(TextCleaner.clean("it was actually fine"), "It was actually fine.")
        XCTAssertEqual(TextCleaner.clean("i said no to the offer"), "I said no to the offer.")
    }
}
