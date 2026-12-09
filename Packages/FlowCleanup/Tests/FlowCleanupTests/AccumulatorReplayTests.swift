import XCTest
@testable import FlowCleanup

/// Sequences seen from the Simulator's server recognizer (Simulator test run 48225795034): every partial is marked as
/// an ended utterance and the next one replays the task with the last word revised.
final class AccumulatorReplayTests: XCTestCase {
    private func feedAllEnded(_ partials: [String]) -> String {
        var a = TranscriptAccumulator()
        a.beginTask()
        for p in partials { a.update(p, utteranceEnded: true) }
        a.update(partials.last!, isFinal: true)
        a.finish()
        return a.text
    }

    func testRevisedReplayReplacesInsteadOfAppending() {
        let out = feedAllEnded(["Let", "Let's meet on", "Let's meet on Monday", "Let's meet on Monday no",
                                "Let's meet on Monday no wait make", "Let's meet on Monday no wait make that Tuesday at three"])
        XCTAssertEqual(out, "Let's meet on Monday no wait make that Tuesday at three")
    }

    func testRevisionOfLastWord() {
        let out = feedAllEnded(["Send a report to John scratch that send", "Send a report to John scratch that sent it to",
                                "Send a report to John scratch that sent it to Mario and copy the whole team"])
        XCTAssertEqual(out, "Send a report to John scratch that sent it to Mario and copy the whole team")
    }

    func testIApostropheM() {
        XCTAssertEqual(feedAllEnded(["I", "I'm so", "I'm sorry I was thinking"]), "I'm sorry I was thinking")
    }

    func testNewUtteranceAfterShortOneIsKept() {
        var a = TranscriptAccumulator()
        a.beginTask()
        a.update("Okay", utteranceEnded: true)
        a.update("So we should go", utteranceEnded: true)
        a.finish()
        XCTAssertEqual(a.text, "Okay So we should go")
    }

    func testOnDeviceStyleUtterancesStillJoin() {
        var a = TranscriptAccumulator()
        a.beginTask()
        a.update("This is item one")
        a.update("This is item one.", utteranceEnded: true)
        a.update("This is item two")
        a.update("This is item two.", utteranceEnded: true)
        a.update("This is item two and three")
        a.finish()
        XCTAssertEqual(a.text, "This is item one. This is item two. This is item two and three")
    }
}
