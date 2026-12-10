import Foundation

/// App settings (UserDefaults keys and their defaults).
enum Prefs {
    static let aiPolish = "aiPolish"
    static let spokenPunctuation = "spokenPunctuation"
    /// SFSpeechRecognitionRequest.addsPunctuation. Off by default so cleanup gets the plain words.
    static let autoPunctuation = "appleAutoPunctuation"
    /// Software gain for quiet / whispered speech.
    static let boostQuiet = "boostQuietSpeech"
    /// AVAudioEngine voice processing (noise suppression + AGC). Experimental.
    static let voiceProcessing = "voiceProcessing"
    /// Minutes an idle dictation session stays alive in the background. 0 = until stopped.
    static let sessionMinutes = "sessionMinutes"
    /// After the keyboard opens the app, switch back to the app being typed in.
    static let autoReturn = "autoReturnToApp"
    /// Test Lab: keep a .m4a of each recording.
    static let saveAudio = "saveTestLabAudio"
    static let vocabulary = "customVocabulary"
    static let cleanupEngine = "cleanupEngine"
    static let speechEngine = "speechEngine"
    /// Apple Intelligence cleanup chunk size (LLMPolisher): "standard" (~130 words), "large" (~300), "whole" (one chunk).
    static let appleChunkSize = "appleChunkSize"
    /// Apple Intelligence cleanup prompt variant (ApplePromptVariant raw value); "compact" is the default
    /// (lab winner, runs 3–4). The value may also be "custom:<uuid>" for a custom prompt chosen in the Prompt Test Lab;
    /// see PromptChoice. A custom id that no longer exists falls back to Compact.
    static let applePromptVariant = "applePromptVariant"
    /// Prompt Test Lab: which prompts (built-in rawValues and "custom:<uuid>" ids) participate in a
    /// run. Absent = all built-ins; custom prompts are included only when checked.
    static let promptLabSelection = "promptLabSelection"
    /// Onboard cleanup model (LLMModel raw value) and whether its download may use cellular data.
    static let llmModel = "onboardModel"
    static let allowCellularDownload = "allowCellularModelDownload"
    /// Whisper tier (WhisperVariant raw value).
    static let whisperVariant = "whisperVariant"

    static let defaultVocabulary = "Stephen Kemp\nFlow Dictate\nApple Intelligence\niPhone\nGitHub\nAustin"
    static let defaultSessionMinutes = 60

    static func bool(_ key: String, default fallback: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }

    static func string(_ key: String, default fallback: String) -> String {
        UserDefaults.standard.string(forKey: key) ?? fallback
    }

    static var sessionLength: Int {
        UserDefaults.standard.object(forKey: sessionMinutes) as? Int ?? defaultSessionMinutes
    }

    /// One word or phrase per line. Passed to the recognizer as contextualStrings and used to spell names in cleanup.
    static var vocabularyWords: [String] {
        let text = string(vocabulary, default: defaultVocabulary)
        return text.split(whereSeparator: { $0 == "\n" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(100)
            .map { String($0) }
    }
}
