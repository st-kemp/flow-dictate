import AVFoundation
import Foundation

struct SpeechConfig {
    var addsPunctuation: Bool
    var contextualStrings: [String]
}

/// A speech-to-text engine that is fed microphone buffers. Apple Speech is the first; a Whisper-style on-device
/// engine can plug in here (register it in SpeechEngines) and then shows up in the Settings picker.
@MainActor
protocol SpeechEngine: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var isAvailable: Bool { get }
    /// Whole transcript so far, for the live display.
    var onTranscript: ((String) -> Void)? { get set }
    /// Something went wrong mid-recording (the transcript so far is kept).
    var onProblem: ((String) -> Void)? { get set }
    /// Starts recognizing. False if the engine can't run now.
    func begin(_ config: SpeechConfig) -> Bool
    /// Called on the audio thread for every microphone buffer while recording.
    nonisolated func feed(_ buffer: AVAudioPCMBuffer)
    /// Stops, waits for the last words, and returns the complete raw transcript.
    func finish() async -> String
    func cancel()
}

struct SpeechEngineInfo: Identifiable, Hashable {
    let id: String
    let displayName: String
}

@MainActor
enum SpeechEngines {
    static let defaultID = "apple-speech"

    /// Engines the picker offers. Add new engines here and in make(id:).
    static var infos: [SpeechEngineInfo] {
        var list = [SpeechEngineInfo(id: "apple-speech", displayName: "Apple Speech (on-device)")]
        if WhisperSupport.isCompiledIn {
            list.append(SpeechEngineInfo(id: WhisperVariant.small.engineID, displayName: "Whisper mode (small.en)"))
            list.append(SpeechEngineInfo(id: WhisperVariant.base.engineID, displayName: "Whisper mode fast (base.en)"))
        }
        return list
    }

    static func make(id: String) -> SpeechEngine {
        if WhisperSupport.isCompiledIn, let variant = WhisperVariant.forEngine(id) {
            return WhisperSpeechEngine(variant: variant)
        }
        return AppleSpeechEngine()
    }
}
