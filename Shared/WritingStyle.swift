import Foundation

/// Tone for the AI cleanup, picked from the keyboard's menu or the app's settings.
/// The rule-based cleanup ignores it (it stays neutral).
enum WritingStyle: String, CaseIterable, Identifiable {
    case veryCasual, casual, professional, formal

    var id: String { rawValue }

    static let defaultStyle: WritingStyle = .casual

    var title: String {
        switch self {
        case .veryCasual: return "Very casual"
        case .casual: return "Casual"
        case .professional: return "Professional"
        case .formal: return "Formal"
        }
    }

    var subtitle: String {
        switch self {
        case .veryCasual: return "Texts to friends"
        case .casual: return "Everyday messages"
        case .professional: return "Work email and Slack"
        case .formal: return "Letters and official notes"
        }
    }

    /// Added to the on-device model's prompt. Tone only: the content rules (keep everything, add nothing) still apply.
    var toneInstruction: String {
        switch self {
        case .veryCasual:
            return "Tone: very casual, like a text to a friend. Keep the speaker's slang and contractions, keep it short " +
                "and relaxed, and use light punctuation. Do not add emoji."
        case .casual:
            return "Tone: casual and friendly. Keep contractions and the speaker's everyday wording."
        case .professional:
            return "Tone: professional and clear, for work email or chat. Smooth awkward phrasing and drop slang, but keep " +
                "the speaker's words and every point they made."
        case .formal:
            return "Tone: formal. Use complete sentences, no slang, and write out contractions (\"do not\" instead of " +
                "\"don't\"), but keep every point the speaker made."
        }
    }
}

/// Shared between the app and the keyboard: a small file in the App Group container, with this process's own
/// defaults as a fallback. Without a shared container the keyboard also announces its choice with a Darwin
/// notification (style.<name>) and passes it in the flowdictate:// URL, and the app stores it.
enum StyleStore {
    private static let key = "fd.writingStyle"
    private static let file = "style.json"

    static var current: WritingStyle {
        get {
            if let raw = SharedFiles.read(file)?["style"] as? String, let style = WritingStyle(rawValue: raw) { return style }
            if let raw = UserDefaults.standard.string(forKey: key), let style = WritingStyle(rawValue: raw) { return style }
            return WritingStyle.defaultStyle
        }
        set {
            SharedFiles.write(file, ["style": newValue.rawValue, "time": Date().timeIntervalSince1970])
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
        }
    }

    /// Keyboard side: store the choice and announce it to the app (the app may not share our files).
    static func choose(_ style: WritingStyle) {
        current = style
        DarwinNotifier.post(DarwinName.style(style.rawValue))
    }
}
