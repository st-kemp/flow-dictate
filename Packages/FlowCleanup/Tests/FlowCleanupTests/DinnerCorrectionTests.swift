import XCTest
@testable import FlowCleanup

/// Stephen's keyboard dictation on v4 (2026-12-09): the LLM punctuated it but applied neither "actually maybe"
/// correction and reworded "How does 8:30 PM sound" into "How about 8:30 PM".
final class DinnerCorrectionTests: XCTestCase {
    let raw = "I'm thinking we could go for dinner this Tuesday actually maybe Wednesday how does 8:30 PM sound at the Italian place actually maybe we should go to the German restaurant instead does that work for you"
    let expected = "I'm thinking we could go for dinner Wednesday. How does 8:30 PM sound at the German restaurant? Does that work for you?"
    let llmV4 = "I'm thinking we could go for dinner this Tuesday, actually maybe Wednesday. How about 8:30 PM at the Italian place? Actually, maybe we should go to the German restaurant instead. Does that work for you?"

    func testRulesResolveActuallyMaybe() {
        XCTAssertEqual(TextCleaner.clean(raw), expected)
    }

    func testRulesLeaveSimilarPhrasesAlone() {
        XCTAssertEqual(TextCleaner.clean("I actually maybe want to go later"), "I actually maybe want to go later.")
        XCTAssertEqual(TextCleaner.clean("we went to the shop and bought bread instead"), "We went to the shop and bought bread instead.")
        XCTAssertEqual(TextCleaner.clean("the thing is that we are out of time"), "The thing is that we are out of time.")
        XCTAssertEqual(TextCleaner.clean("I wonder how does it work"), "I wonder how does it work.")
    }

    func testWordingGuardRejectsTheLLMOutput() {
        let rules = TextCleaner.clean(raw)
        XCTAssertTrue(OutputGuard.check(raw: raw, output: llmV4, rules: rules).isOK, "guard v1 lets it through")
        let v = OutputGuard.checkWording(raw: raw, output: llmV4, rules: rules)
        XCTAssertFalse(v.isOK)
    }

    func testWordingGuardAcceptsAGoodLLMOutput() {
        let rules = TextCleaner.clean(raw)
        XCTAssertTrue(OutputGuard.checkWording(raw: raw, output: expected, rules: rules).isOK)
    }
}
