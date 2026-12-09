import XCTest
@testable import FlowCleanup

/// Built from Stephen's first Test Lab run (iPhone 17 Pro Max, v3): real transcripts and real model output.
final class Run1RegressionTests: XCTestCase {
    func rules(_ s: String) -> String { TextCleaner.clean(s) }

    // MARK: Rules on the transcripts as heard (Apple punctuation on) and as they will arrive now (off)

    func testCorrectionsWithApplePunctuation() {
        XCTAssertEqual(rules("Let's meet on Monday no wait make that Tuesday at three"), "Let's meet on Tuesday at three.")
        XCTAssertEqual(rules("The call is at 2:30 no wait 3:30 tomorrow"), "The call is at 3:30 tomorrow.")
        XCTAssertEqual(rules("Call Dave scratch that. Call Sarah and tell her the files are ready."), "Call Sarah and tell her the files are ready.")
        XCTAssertEqual(rules("Thanks for the update. I'll review it tomorrow. Scratch that."), "Thanks for the update.")
        XCTAssertEqual(rules("Email it to mike@gmail.com no wait mike@outlook.com"), "Email it to mike@outlook.com.")
    }

    func testUnpunctuatedInputFromTheRecognizer() {
        XCTAssertEqual(rules("um so i was thinking uh we could move the call to next week if that works"),
                       "So I was thinking we could move the call to next week if that works.")
        XCTAssertEqual(rules("let's meet on monday no wait make that tuesday at three"), "Let's meet on Tuesday at three.")
        XCTAssertEqual(rules("call dave scratch that call sarah and tell her the files are ready"), "Call Sarah and tell her the files are ready.")
        XCTAssertEqual(rules("send the report to john actually make that mary"), "Send the report to Mary.")
        XCTAssertEqual(rules("dear team comma thanks for your hard work period see you monday"), "Dear team, thanks for your hard work. See you Monday.")
    }

    func testBulletPointHeardAsBulletDotTwo() {
        let out = rules("things to pack for the trip bullet point passport and boarding pass bullet point sunscreen and sunglasses bullet .2 pairs of comfortable shoes bullet point snacks for the flight")
        XCTAssertTrue(out.contains("- Two pairs of comfortable shoes"), out)
        XCTAssertFalse(out.contains("bullet"), out)
    }

    func testNumberFourHeardAsUnderFour() {
        let out = rules("Here's how to reset the router number one unplug the power cable from the back number two wait 30 seconds number three plug it back in under four wait until the light turns solid green number five reconnect your devices")
        XCTAssertTrue(out.contains("\n4. Wait until the light turns solid green"), out)
        XCTAssertTrue(out.contains("\n5. Reconnect your devices"), out)
    }

    func testUnderIsLeftAloneOutsideNumberedLists() {
        XCTAssertEqual(rules("the cat is under four blankets"), "The cat is under four blankets.")
    }

    // MARK: Post-polish of the model's real output

    func testPostPolishFixesTheModelsSmallMistakes() {
        let model = "For lunch, we need three things:  \n1. Finalize the pricing page.  \n2. Get legal to approve the terms of service.  \n3. Schedule the announcement."
        let out = PostPolish.finish(model)
        XCTAssertFalse(out.contains("  \n"))
        XCTAssertTrue(out.contains("things:\n1."))
        XCTAssertEqual(PostPolish.finish("Things to pack:\n- passport\n- two pairs of shoes"), "Things to pack:\n- Passport\n- Two pairs of shoes")
    }

    func testPostPolishQuestionMarks() {
        XCTAssertEqual(PostPolish.finish("So I was thinking we could move the call to next week. Now if that works?"),
                       "So I was thinking we could move the call to next week. Now if that works.")
        XCTAssertEqual(PostPolish.finish("I'm sorry I was thinking we could move the call. You know if that works?"),
                       "I'm sorry I was thinking we could move the call. You know if that works.")
        XCTAssertEqual(PostPolish.finish("Hey, are you still coming tonight?"), "Hey, are you still coming tonight?")
        XCTAssertEqual(PostPolish.finish("Let's do it again next month?", fixQuestions: false), "Let's do it again next month?")
        XCTAssertEqual(PostPolish.finish("It was great. Can you let me know when I should expect payment?"),
                       "It was great. Can you let me know when I should expect payment?")
    }

    func testPostPolishClosingPeriod() {
        XCTAssertEqual(PostPolish.finish("My email is john.smith@gmail.com"), "My email is john.smith@gmail.com.")
        XCTAssertEqual(PostPolish.finish("Thanks"), "Thanks")
        XCTAssertEqual(PostPolish.finish("Hi Sarah,\n\nThanks for the proposal.\n\nBest,\nStephen"), "Hi Sarah,\n\nThanks for the proposal.\n\nBest,\nStephen")
    }

    func testPostPolishSplitsLongBlockIntoParagraphs() {
        let model = "So the main thing from today's meeting is that we're moving launch from March to April because the design team needs more time to finish the onboarding flow and we also found a bug in the payment screen that could affect refunds. The engineering team thinks they can fix it in about two weeks, but they want to run a full round of testing afterwards, which adds another week on top of that. On the marketing side we don't need to change much. We'll have to push back the press release and the email campaign by a month. I talked to Jessica and she's fine with that as long as we lock the new date by the end of this week. My plan is to send out a revised timeline tomorrow morning and then set up a call on Thursday to confirm everyone is on board?"
        let out = PostPolish.finish(model)
        let paragraphs = out.components(separatedBy: "\n\n")
        XCTAssertGreaterThanOrEqual(paragraphs.count, 3, out)
        XCTAssertTrue(out.hasSuffix("on board."))
        XCTAssertTrue(paragraphs.contains { $0.hasPrefix("On the marketing side") }, out)
        // No words lost.
        XCTAssertEqual(out.split(whereSeparator: { $0.isWhitespace }).count, model.split(whereSeparator: { $0.isWhitespace }).count)
    }

    func testShortTextsAreNeverSplit() {
        let short = "Thanks for the update. I'll review it tomorrow. Talk soon. Bye."
        XCTAssertEqual(PostPolish.finish(short), short)
    }

    // MARK: Guardrails against the model's real mistakes

    func testCorrectionResidueIsDetected() {
        XCTAssertEqual(PolishValidator.correctionResidue(in: "Let's meet on Monday. No wait, make that Tuesday at three.", reference: "Let's meet on Tuesday at three."), "no wait")
        XCTAssertEqual(PolishValidator.correctionResidue(in: "Call Sarah and tell her the files are ready. Call Dave scratch that.", reference: "Call Sarah and tell her the files are ready."), "scratch that")
        XCTAssertNil(PolishValidator.correctionResidue(in: "Let's meet on Tuesday at three.", reference: "Let's meet on Tuesday at three."))
        // The speaker really said it and the rules kept it: not residue.
        XCTAssertNil(PolishValidator.correctionResidue(in: "He said no wait and left.", reference: "He said no wait and left."))
    }

    func testModelEchoingItsFormatInstructionsIsRejected() {
        let reference = "Email it to mike@outlook.com."
        let echo = "Respond using the following JSON format: email it to mike@outlook.com"
        XCTAssertNil(PolishValidator.accept(echo, original: "email it to mike at gmail dot com no wait mike at outlook dot com", reference: reference))
    }

    func testChunkerCutsUnpunctuatedSpeechBeforeConjunctions() {
        let clause = "we talked about the budget and then moved on to the schedule"
        let text = Array(repeating: clause, count: 25).joined(separator: " and ")
        let chunks = PolishChunker.chunks(text)
        XCTAssertGreaterThan(chunks.count, 2)
        for c in chunks { XCTAssertLessThanOrEqual(PolishChunker.wordCount(c), PolishChunker.defaultMax) }
        XCTAssertEqual(chunks.joined(separator: " "), text)
        // Most chunks after the first start at a conjunction instead of mid-clause.
        let startsAtBreak = chunks.dropFirst().filter { PolishChunker.breakWords.contains($0.split(separator: " ").first.map(String.init) ?? "") }
        XCTAssertGreaterThanOrEqual(startsAtBreak.count, chunks.count - 2)
    }

    // MARK: Quiet speech

    func testGainNormalizerLiftsQuietSpeechAndLeavesLoudAlone() {
        var n = GainNormalizer()
        func buffer(amplitude: Float) -> [Float] { (0..<1024).map { amplitude * sinf(Float($0) * 0.2) } }
        func rms(_ b: [Float]) -> Float { (b.reduce(0) { $0 + $1 * $1 } / Float(b.count)).squareRoot() }
        var quiet = buffer(amplitude: 0.02)
        let before = rms(quiet)
        for _ in 0..<40 {
            quiet = buffer(amplitude: 0.02)
            quiet.withUnsafeMutableBufferPointer { n.process($0.baseAddress!, count: $0.count) }
        }
        XCTAssertGreaterThan(rms(quiet), before * 4)
        XCTAssertLessThanOrEqual(quiet.map { abs($0) }.max() ?? 0, 1.0)

        var loud = GainNormalizer()
        var b = buffer(amplitude: 0.5)
        let loudBefore = rms(b)
        b.withUnsafeMutableBufferPointer { loud.process($0.baseAddress!, count: $0.count) }
        XCTAssertEqual(rms(b), loudBefore, accuracy: 0.02)
    }

    func testGainNormalizerDoesNotPumpUpSilence() {
        var n = GainNormalizer()
        for _ in 0..<50 {
            var hiss = (0..<1024).map { _ in Float.random(in: -0.001...0.001) }
            hiss.withUnsafeMutableBufferPointer { n.process($0.baseAddress!, count: $0.count) }
        }
        XCTAssertEqual(n.gain, 1, accuracy: 0.001)
    }
}
