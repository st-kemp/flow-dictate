import XCTest
@testable import FlowCleanup

final class TranscriptAndChunkTests: XCTestCase {
    // iOS 18+ on-device: each utterance restarts bestTranscription, the end of an utterance carries metadata,
    // and the final result only repeats the last utterance.
    func testAccumulatorKeepsUtterancesAcrossPauses() {
        var a = TranscriptAccumulator()
        a.update("Hello")
        a.update("Hello there")
        a.update("Hello there.", utteranceEnded: true)
        a.update("How")
        a.update("How are you")
        a.update("How are you doing today?", utteranceEnded: true)
        a.update("How are you doing today?", isFinal: true)
        XCTAssertEqual(a.text, "Hello there. How are you doing today?")
    }

    // No utterance-end flag at all: a much shorter, different partial is a restart.
    func testAccumulatorDetectsSilentRestart() {
        var a = TranscriptAccumulator()
        a.update("I need to pick up the dry cleaning before five")
        a.update("And then")
        a.update("And then call mom")
        a.update("And then call mom about Sunday", isFinal: true)
        XCTAssertEqual(a.text, "I need to pick up the dry cleaning before five And then call mom about Sunday")
    }

    // Older iOS / server: every result has the whole task so far.
    func testAccumulatorHandlesCumulativeResults() {
        var a = TranscriptAccumulator()
        a.update("Hello there.", utteranceEnded: true)
        a.update("Hello there. How")
        a.update("Hello there. How are you?", utteranceEnded: true)
        a.update("Hello there. How are you?", isFinal: true)
        XCTAssertEqual(a.text, "Hello there. How are you?")
    }

    // Normal revisions of the same utterance are not restarts.
    func testAccumulatorRevisionsReplace() {
        var a = TranscriptAccumulator()
        a.update("Let's meet on")
        a.update("Let's meet on Monday")
        a.update("Let's meet on Monday no")
        a.update("Let's meet on Monday. No wait, Tuesday.")
        XCTAssertEqual(a.text, "Let's meet on Monday. No wait, Tuesday.")
    }

    // A task that ended on its own (time limit / error) and a new task: text from both is kept.
    func testAccumulatorAcrossTasks() {
        var a = TranscriptAccumulator()
        a.update("First part of the message")
        a.finish()
        a.beginTask()
        a.update("Second part")
        a.update("Second part of it.", isFinal: true)
        XCTAssertEqual(a.text, "First part of the message Second part of it.")
    }

    func testAccumulatorLongDictation() {
        var a = TranscriptAccumulator()
        var expected: [String] = []
        for i in 1...60 {
            let sentence = "This is sentence number \(i) of a long dictation about the project plan."
            let words = sentence.split(separator: " ")
            for n in 1..<words.count { a.update(words.prefix(n).joined(separator: " ")) }
            a.update(sentence, utteranceEnded: true)
            expected.append(sentence)
        }
        a.update(expected.last!, isFinal: true)
        XCTAssertEqual(a.text, expected.joined(separator: " "))
        XCTAssertEqual(a.segments.count, 60)
    }

    func testChunkerShortTextIsOneChunk() {
        XCTAssertEqual(PolishChunker.chunks("Book a table for five."), ["Book a table for five."])
        XCTAssertEqual(PolishChunker.chunks("   "), [])
    }

    func testChunkerSplitsLongTextAtSentencesWithoutLosingWords() {
        let sentences = (1...40).map { "Sentence \($0) has a few words about the launch plan for next week." }
        let text = sentences.joined(separator: " ")
        let chunks = PolishChunker.chunks(text)
        XCTAssertGreaterThan(chunks.count, 2)
        for c in chunks {
            XCTAssertLessThanOrEqual(PolishChunker.wordCount(c), PolishChunker.defaultMax)
            XCTAssertTrue(c.hasSuffix("."))
        }
        XCTAssertEqual(chunks.joined(separator: " "), text)
    }

    func testChunkerSplitsRunOnWithoutPunctuation() {
        let text = Array(repeating: "and then we talked about the budget", count: 60).joined(separator: " ")
        let chunks = PolishChunker.chunks(text)
        XCTAssertGreaterThan(chunks.count, 1)
        for c in chunks { XCTAssertLessThanOrEqual(PolishChunker.wordCount(c), PolishChunker.defaultMax) }
        XCTAssertEqual(chunks.joined(separator: " "), text)
    }

    func testChunkerKeepsCorrectionWithPreviousSentence() {
        let filler = (1...12).map { "Filler sentence \($0) talks about some details." }.joined(separator: " ")
        let text = filler + " Let's meet on Monday. No wait, make that Tuesday. " + filler
        let chunks = PolishChunker.chunks(text)
        XCTAssertTrue(chunks.contains { $0.contains("Monday. No wait, make that Tuesday.") })
    }

    func testValidatorRejectsSummary() {
        let raw = "um so i wanted to give you a quick update on the kitchen project the cabinets arrived on tuesday " +
            "and the installer is coming thursday morning uh the countertop people said two weeks for the quartz " +
            "and we still need to pick the backsplash tile so can you send me the three options you liked"
        var options = CleanupOptions()
        options.spokenPunctuation = true
        let rules = TextCleaner.clean(raw, options: options)
        let summary = "Kitchen update: cabinets arrived, installer Thursday, countertops in two weeks."
        XCTAssertNil(PolishValidator.accept(summary, original: raw, reference: rules))
        let good = "I wanted to give you a quick update on the kitchen project. The cabinets arrived on Tuesday, and " +
            "the installer is coming Thursday morning. The countertop people said two weeks for the quartz, and we " +
            "still need to pick the backsplash tile. Can you send me the three options you liked?"
        XCTAssertNotNil(PolishValidator.accept(good, original: raw, reference: rules))
    }

    func testValidatorAllowsBoundedDropForCorrections() {
        let raw = "thanks for the update i'll review it tomorrow scratch that"
        XCTAssertNotNil(PolishValidator.accept("Thanks for the update.", original: raw, reference: "Thanks for the update."))
    }
}
