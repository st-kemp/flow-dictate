import SwiftUI

@main
struct FlowDictateApp: App {
    @StateObject private var dictation = DictationController()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Learn the host app from the keyboard's state as soon as the keyboard opens us (see HostAppObserver).
        HostAppObserver.shared.start()
        // v4: the onboard model becomes the default cleanup engine (rules until it is downloaded).
        CleanupEngines.migrateToV4()
        OnboardLLMEngine.installObservers()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                if dictation.showHandoff {
                    RecordingStartedView()
                        .transition(.opacity)
                }
            }
            .environmentObject(dictation)
            .onOpenURL { dictation.handle(url: $0) }
            .overlay(alignment: .top) {
                if SelfTestRunner.isRequested { SelfTestOverlay() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { dictation.dismissHandoff() }
            }
        }
    }
}

/// What the user sees when the keyboard sent them here: no home screen, just the state of the handoff.
struct RecordingStartedView: View {
    @EnvironmentObject private var dictation: DictationController

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: dictation.phase == .listening ? "waveform.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(dictation.errorMessage == nil ? Color.red : Color.orange)
                    .symbolEffect(.pulse, isActive: dictation.phase == .listening)
                Text(dictation.errorMessage ?? dictation.handoffMessage)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("handoffMessage")
                if dictation.errorMessage != nil || !dictation.handoffReturned {
                    Button("Open Flow Dictate") { dictation.dismissHandoff() }
                        .buttonStyle(.bordered)
                }
            }
            .padding(32)
        }
        .accessibilityIdentifier("recordingStarted")
    }
}
