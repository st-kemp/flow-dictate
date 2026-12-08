import SwiftUI

@main
struct FlowDictateApp: App {
    @StateObject private var dictation = DictationController()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(dictation)
                .onOpenURL { dictation.handle(url: $0) }
                .overlay(alignment: .top) {
                    if SelfTestRunner.isRequested { SelfTestOverlay() }
                }
        }
    }
}

enum Prefs {
    static let aiPolish = "aiPolish"
    static let spokenPunctuation = "spokenPunctuation"

    static func bool(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
