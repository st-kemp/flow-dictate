import XCTest
@testable import FlowCleanup

final class LLMPromptTests: XCTestCase {
    func testMessagesMatchEvalLayout() {
        let m = LLMPromptV4.messages(transcript: "hello there")
        XCTAssertEqual(m.first?.role, "system")
        XCTAssertEqual(m.count, 2 + LLMPromptV4.shots.count * 2)
        XCTAssertEqual(m.last?.content, "Transcript: hello there")
        XCTAssertTrue(LLMPromptV4.system.hasPrefix("You clean up voice-dictation transcripts"))
    }

    func testChatMLIsPrefixPlusSuffix() {
        let prefix = LLMPromptV4.chatMLPrefix
        XCTAssertTrue(prefix.hasPrefix("<|im_start|>system\n"))
        XCTAssertTrue(prefix.hasSuffix("<|im_end|>\n"))
        XCTAssertEqual(prefix.components(separatedBy: "<|im_start|>assistant\n").count - 1, LLMPromptV4.shots.count)
        let suffix = LLMPromptV4.chatMLSuffix(transcript: "a b")
        XCTAssertEqual(suffix, "<|im_start|>user\nTranscript: a b<|im_end|>\n<|im_start|>assistant\n")
    }

    func testTokenLimitMatchesEval() {
        XCTAssertEqual(LLMPromptV4.maxTokens(inputTokens: 8), 100)
        XCTAssertEqual(LLMPromptV4.maxTokens(inputTokens: 1000), 1500)
    }
}
