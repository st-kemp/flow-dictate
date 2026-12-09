import XCTest
@testable import FlowCleanup

final class LLMBackendPolicyTests: XCTestCase {
    func testKeyboardSessionsStayOnCPU() {
        XCTAssertFalse(LLMBackendPolicy.useGPU(appActive: true, keyboardSession: true))
        XCTAssertFalse(LLMBackendPolicy.useGPU(appActive: false, keyboardSession: true))
    }

    func testInAppSessionsUseMetalOnlyInTheForeground() {
        XCTAssertTrue(LLMBackendPolicy.useGPU(appActive: true, keyboardSession: false))
        XCTAssertFalse(LLMBackendPolicy.useGPU(appActive: false, keyboardSession: false))
    }

    func testPromptV5IsTheOneTheAppUses() {
        XCTAssertEqual(LLMPromptV5.version, "v5")
        XCTAssertTrue(LLMPromptV5.chatMLPrefix.hasPrefix("<|im_start|>system\n"))
        XCTAssertTrue(LLMPromptV5.chatMLSuffix(transcript: "hi").hasSuffix("<|im_start|>assistant\n"))
    }
}
