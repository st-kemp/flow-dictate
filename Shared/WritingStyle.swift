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

/// Shared between the app and the keyboard through the App Group, with this process's own defaults as a fallback
/// (free sideloading sometimes leaves the App Group unprovisioned; the keyboard then also passes the style in the
/// flowdictate:// URL).
enum StyleStore {
    private static let key = "fd.writingStyle"

    private static var stores: [UserDefaults] {
        var out: [UserDefaults] = []
        if let group = UserDefaults(suiteName: AppConfig.appGroupID) { out.append(group) }
        out.append(.standard)
        return out
    }

    static var current: WritingStyle {
        get {
            for store in stores {
                if let raw = store.string(forKey: key), let style = WritingStyle(rawValue: raw) { return style }
            }
            return WritingStyle.defaultStyle
        }
        set {
            for store in stores { store.set(newValue.rawValue, forKey: key) }
        }
    }
}
