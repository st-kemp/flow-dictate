import XCTest
@testable import FlowCleanup

/// Rule changes proposed by flowdictate-evals phase 2 (patches/flowcleanup-phase2-rules.diff).
final class Phase2RuleTests: XCTestCase {
    func clean(_ s: String) -> String { TextCleaner.clean(s) }

    func testSpokenQuotes() {
        XCTAssertEqual(clean("she said open quote call me tomorrow close quote and hung up"), "She said, \"Call me tomorrow\" and hung up.")
        // no closing command: words stay as they are
        XCTAssertFalse(clean("open quote the file").contains("\""))
    }

    func testCommandWordsAfterADeterminerAreLiteral() {
        XCTAssertEqual(clean("the new line of products launches today"), "The new line of products launches today.")
        XCTAssertEqual(clean("he works at a new paragraph"), "He works at a new paragraph.")
        XCTAssertEqual(clean("i have a full stop at the end of the line"), "I have a full stop at the end of the line.")
        XCTAssertEqual(clean("don't forget the comma splice rule"), "Don't forget the comma splice rule.")
        // still commands after ordinary words
        XCTAssertEqual(clean("add eggs new line add milk"), "Add eggs\nAdd milk")
    }

    func testSplitMeridiem() {
        XCTAssertEqual(clean("the meeting is at three thirty p m"), "The meeting is at 3:30 PM.")
        XCTAssertEqual(clean("call me at seven a m"), "Call me at 7 AM.")
        XCTAssertEqual(clean("i got a m and a p"), "I got a m and a p.")
    }

    func testIntentionalRepeats() {
        XCTAssertEqual(clean("that was a long long time ago"), "That was a long long time ago.")
        XCTAssertEqual(clean("we we need to talk"), "We need to talk.")
    }
}

final class Phase2LLMTests: XCTestCase {
    func testPromptV5Layout() {
        let m = LLMPromptV5.messages(transcript: "hello")
        XCTAssertEqual(m.count, 2 + LLMPromptV5.shots.count * 2)
        XCTAssertTrue(LLMPromptV5.system.contains("Keep repeats that are grammatical"))
        XCTAssertTrue(LLMPromptV5.chatMLPrefix.hasPrefix("<|im_start|>system\n"))
    }
    func testGrammarAllowsOnlyHeardWords() {
        let g = AllowedWordsGrammar.build(transcript: "call mom at three", rules: "Call Mom at 3.")
        XCTAssertTrue(g.contains("\"Mom\"") && g.contains("\"mom\"") && g.contains("\"CALL\""))
        XCTAssertFalse(g.contains("\"dad\""))
        XCTAssertTrue(g.hasPrefix("root ::= tok+"))
    }
    func testGuardV3BlocksRewording() {
        XCTAssertFalse(OutputGuard.checkV3(raw: "so like i went to the store and like they were out of everything",
            output: "So I went to the store and everything was out of stock.", rules: "So like I went to the store and like they were out of everything.").isOK)
        XCTAssertTrue(OutputGuard.checkV3(raw: "um tell priya the demo is on wednesday no wait thursday",
            output: "Tell Priya the demo is on Thursday.", rules: "Tell Priya the demo is on Wednesday no wait Thursday.").isOK)
    }
}
