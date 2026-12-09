import XCTest
@testable import FlowCleanup

final class ChunkJoinTests: XCTestCase {
    func testChunksAreJoinedWithASpace() {
        XCTAssertEqual(ChunkJoin.join(["First part.", "Second part."]), "First part. Second part.")
    }

    func testLineBreaksAtPieceEdgesAreKept() {
        XCTAssertEqual(ChunkJoin.join(["Intro:\n", "- one"]), "Intro:\n- one")
        XCTAssertEqual(ChunkJoin.join(["Para one.", "\n\nPara two."]), "Para one.\n\nPara two.")
    }

    func testNoWayIsACorrectionMarker() {
        let out = TextCleaner.clean("set the alarm for six no way seven")
        XCTAssertEqual(out, "Set the alarm for seven.")
    }
}
