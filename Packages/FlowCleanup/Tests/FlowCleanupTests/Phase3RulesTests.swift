import XCTest
@testable import FlowCleanup

/// Phase 3 — deterministic rules/PostPolish fixes (accuracy plan §6 step 3 / Phase 1.1).
/// Each fix targets specific held-out failures of the best config (rules-v5 -> Qwen2.5-1.5B v5+grammar -> guard v3).
final class Phase3RulesTests: XCTestCase {

    // MARK: 1. Email sign-off line break (h133/h138/h139) — PostPolish, so it applies to every
    // engine's final text (rules, Apple FM, onboard LLM), not just the rules path.

    func testPostPolishSplitsSignOffOntoOwnLine() {
        // Rules-shaped output: sign-off is its own paragraph, name on the same line, trailing period.
        XCTAssertEqual(
            PostPolish.finish("Hi Priya,\n\nAttached is the updated budget. Let me know if you have questions.\n\nThanks, Stephen."),
            "Hi Priya,\n\nAttached is the updated budget. Let me know if you have questions.\n\nThanks,\nStephen")
        // LLM-shaped output: sign-off collapsed onto the last body line.
        XCTAssertEqual(
            PostPolish.finish("Just confirming Tuesday at ten works for me. Thanks, Stephen."),
            "Just confirming Tuesday at ten works for me.\n\nThanks,\nStephen")
        XCTAssertEqual(
            PostPolish.finish("Please see the attached invoice for March. Thank you, Stephen"),
            "Please see the attached invoice for March.\n\nThank you,\nStephen")
        XCTAssertEqual(
            PostPolish.finish("Thanks for everything. Best regards, Stephen."),
            "Thanks for everything.\n\nBest regards,\nStephen")
        // Sign-off alone.
        XCTAssertEqual(PostPolish.finish("Thanks, Stephen."), "Thanks,\nStephen")
    }

    func testPostPolishLeavesGoodSignOffsAndThanksAlone() {
        // Already split: unchanged.
        XCTAssertEqual(
            PostPolish.finish("Hi Sarah,\n\nThanks for the proposal.\n\nBest,\nStephen"),
            "Hi Sarah,\n\nThanks for the proposal.\n\nBest,\nStephen")
        // "thanks, Stephen" mid-sentence, not after a sentence boundary: untouched.
        XCTAssertEqual(
            PostPolish.finish("I just wanted to say thanks, Stephen, for all your help."),
            "I just wanted to say thanks, Stephen, for all your help.")
        XCTAssertEqual(PostPolish.finish("Thanks"), "Thanks")
    }

    func testRulesPlusPostPolishEmailSignOff() {
        // End to end on the h133 raw transcript: rules build the paragraphs, PostPolish splits the sign-off.
        let rules = TextCleaner.clean("hi priya comma new paragraph attached is the updated budget period let me know if you have questions period new paragraph thanks comma stephen")
        XCTAssertEqual(
            PostPolish.finish(rules),
            "Hi Priya,\n\nAttached is the updated budget. Let me know if you have questions.\n\nThanks,\nStephen")
    }

    // MARK: 2. List-item periods (h122) — numbered items only; bullets stay bare.

    func testPostPolishAddsPeriodsToNumberedListItems() {
        XCTAssertEqual(
            PostPolish.finish("Steps:\n1. Preheat the oven\n2. Mix the batter\n3. Bake for 30 minutes"),
            "Steps:\n1. Preheat the oven.\n2. Mix the batter.\n3. Bake for 30 minutes.")
        // Items that already end with punctuation are untouched.
        XCTAssertEqual(
            PostPolish.finish("Steps:\n1. Preheat the oven.\n2. Mix the batter?"),
            "Steps:\n1. Preheat the oven.\n2. Mix the batter?")
    }

    func testPostPolishLeavesBulletsAndFragmentsBare() {
        XCTAssertEqual(
            PostPolish.finish("Things to pack:\n- passport\n- two pairs of shoes"),
            "Things to pack:\n- Passport\n- Two pairs of shoes")
        XCTAssertEqual(
            PostPolish.finish("Shopping:\n1. Eggs\n2. Milk"),
            "Shopping:\n1. Eggs\n2. Milk")
    }

    // MARK: 3. Ordinal "twentieth" -> "20th" (h126). Single-digit ordinals stay words per gold.

    func testOrdinalDayConvertsTwoDigitOrdinals() {
        XCTAssertEqual(TextCleaner.clean("the field trip is on the twentieth"), "The field trip is on the 20th.")
        XCTAssertEqual(TextCleaner.clean("they can deliver the first batch by the fifteenth"), "They can deliver the first batch by the 15th.")
        XCTAssertEqual(TextCleaner.clean("the meeting is on the twenty first"), "The meeting is on the 21st.")
    }

    func testSingleDigitOrdinalsStayWords() {
        XCTAssertEqual(TextCleaner.clean("let's meet at noon on the first"), "Let's meet at noon on the first.")
        XCTAssertEqual(TextCleaner.clean("i sent it over on the third"), "I sent it over on the third.")
        XCTAssertEqual(TextCleaner.clean("take the first exit"), "Take the first exit.")
        XCTAssertEqual(TextCleaner.clean("this is the first sentence"), "This is the first sentence.")
    }

    // MARK: 4. Proper-noun spellings (h079/h081) — camel-case mapping, not just capitalize-first.

    func testProperNounSpellings() {
        XCTAssertEqual(TextCleaner.clean("i think i left my ipad at the office"), "I think I left my iPad at the office.")
        XCTAssertEqual(TextCleaner.clean("can you ask mom if she needs anything"), "Can you ask Mom if she needs anything?")
        // "iPad" even at a sentence start, where capitalize-first alone would give "Ipad".
        XCTAssertEqual(TextCleaner.clean("ipad is on the table"), "iPad is on the table.")
    }

    // MARK: 5. Digit-sequence conversion in the rules engine (h090/h100), so guard-v3 fallbacks pass.

    func testDigitSequencesConvert() {
        XCTAssertEqual(TextCleaner.clean("my gate code is four seven one nine"), "My gate code is 4719.")
        XCTAssertEqual(TextCleaner.clean("the code is four oh seven two"), "The code is 4072.")
    }

    func testCountingRunsAndSmallRangesStayWords() {
        // Existing behavior, pinned: counting is not a code.
        XCTAssertEqual(TextCleaner.clean("one two three four five six seven"), "One two three four five six seven.")
        XCTAssertEqual(TextCleaner.clean("three two one go"), "Three two one go.")
        // "two to three weeks" is a range, not a score (g207).
        XCTAssertEqual(TextCleaner.clean("it will take two to three weeks"), "It will take two to three weeks.")
    }

    func testSpokenScoresConvert() {
        XCTAssertEqual(TextCleaner.clean("the score was twenty one to fourteen"), "The score was 21 to 14.")
        XCTAssertEqual(TextCleaner.clean("the final score was fifteen to twelve"), "The final score was 15 to 12.")
    }
}
