import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var dictation: DictationController
    @ObservedObject private var customPrompts = CustomPromptStore.shared
    @AppStorage(Prefs.aiPolish) private var aiPolish = true
    @AppStorage(Prefs.spokenPunctuation) private var spokenPunctuation = true
    @AppStorage(Prefs.autoPunctuation) private var autoPunctuation = false
    @AppStorage(Prefs.boostQuiet) private var boostQuiet = true
    @AppStorage(Prefs.voiceProcessing) private var voiceProcessing = false
    @AppStorage(Prefs.sessionMinutes) private var sessionMinutes = Prefs.defaultSessionMinutes
    @AppStorage(Prefs.autoReturn) private var autoReturn = true
    @AppStorage(Prefs.saveAudio) private var saveAudio = false
    @AppStorage(Prefs.cleanupEngine) private var cleanupEngine = CleanupEngines.defaultID
    @AppStorage(Prefs.appleChunkSize) private var appleChunkSize = AppleChunkSize.standard.rawValue
    @AppStorage(Prefs.applePromptVariant) private var applePromptVariant = ApplePromptVariant.compact.rawValue
    @AppStorage(Prefs.speechEngine) private var speechEngine = SpeechEngines.defaultID
    /// Diagnostic probe arming lives in the shared container (not UserDefaults), so the keyboard can see it.
    @State private var probeArmed = AFMProbeArm.isArmed

    private var cleanupFooter: String {
        let onboard: String = CleanupEngines.onboardLLM.isAvailable ? "ready." : CleanupEngines.onboardLLM.unavailableReason
        let apple: String = LLMPolisher.availabilityDescription
        return "On-device model: " + onboard + " Apple Intelligence: " + apple + " Test Lab always runs every engine. " +
            "The chunk size and prompt only apply when the engine is Apple Intelligence; the prompt variants are for A/B testing the same dictations. " +
            "Custom prompts can be added in the Prompt Test Lab (Settings › Developer)."
    }

    /// The Qwen model picker only does anything when the on-device engine is selected; Apple Intelligence uses
    /// Apple's own model and Rules uses no model.
    private var cleanupModelFooter: String {
        if cleanupEngine == CleanupEngines.onboardLLM.id {
            return "The checked model cleans up dictation while the app is open (4B models on the GPU); keyboard dictation always uses the Qwen2.5 1.5B on the CPU. The model runs after the rules and is checked against them; anything it drops or invents is replaced by the rules output. Downloads and imports are verified with SHA-256."
        }
        return "This model is only used when the cleanup engine is \"On-device model\". Apple Intelligence uses Apple's own model, and Rules uses no model."
    }

    var body: some View {
        Form {
            Section {
                Picker("Speech engine", selection: $speechEngine) {
                    ForEach(SpeechEngines.infos) { Text($0.displayName).tag($0.id) }
                }
                if let variant = WhisperVariant.forEngine(speechEngine) {
                    WhisperModelSection(variant: variant)
                }
                Toggle("Apple auto-punctuation", isOn: $autoPunctuation)
                    .accessibilityIdentifier("autoPunctuationToggle")
                Toggle("Boost quiet speech", isOn: $boostQuiet)
                Toggle("Voice processing (experimental)", isOn: $voiceProcessing)
            } header: {
                Text("Speech recognition")
            } footer: {
                Text("Whisper mode records first and transcribes when you stop (Apple Speech still shows a live preview and is the fallback); the model downloads on first use. " +
                     "Auto-punctuation lets Apple's recognizer add commas and periods itself. Off, cleanup gets plain words and punctuates them (Apple often splits sentences in the wrong places). Boost quiet speech raises soft or whispered speech before it is recognized. Voice processing adds the system's noise suppression and automatic gain; it applies the next time a session starts.")
            }

            Section {
                Toggle("AI cleanup", isOn: $aiPolish)
                Picker("Cleanup engine", selection: $cleanupEngine) {
                    ForEach(CleanupEngines.all, id: \.id) { engine in
                        Text(engine.displayName + (engine.isAvailable ? "" : " (unavailable)")).tag(engine.id)
                    }
                }
                Picker("Apple Intelligence chunk size", selection: $appleChunkSize) {
                    ForEach(AppleChunkSize.allCases, id: \.self) { size in
                        Text(size.title).tag(size.rawValue)
                    }
                }
                .disabled(cleanupEngine != CleanupEngines.appleFM.id)
                Picker("Apple Intelligence prompt", selection: $applePromptVariant) {
                    ForEach(ApplePromptVariant.allCases, id: \.self) { variant in
                        Text(variant.title).tag(variant.rawValue)
                    }
                    ForEach(customPrompts.prompts) { prompt in
                        Text(prompt.name + " (custom)").tag("custom:" + prompt.id.uuidString)
                    }
                }
                .disabled(cleanupEngine != CleanupEngines.appleFM.id)
                Toggle("Spoken punctuation (\"comma\", \"new line\")", isOn: $spokenPunctuation)
            } header: {
                Text("Cleanup")
            } footer: {
                Text(cleanupFooter)
            }

            Section {
                OnboardModelSection()
                    .disabled(cleanupEngine != CleanupEngines.onboardLLM.id)
            } header: {
                Text("Cleanup model")
            } footer: {
                Text(cleanupModelFooter)
            }

            Section {
                NavigationLink("Custom vocabulary") { VocabularyEditor() }
            } footer: {
                Text("Names and words you say often. They are passed to the recognizer as hints and spelled exactly as written in cleanup.")
            }

            Section {
                Picker("Session length", selection: $sessionMinutes) {
                    Text("8 minutes").tag(8)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("Until stopped").tag(0)
                }
                .accessibilityIdentifier("sessionLengthPicker")
                Toggle("Return to the app I was typing in", isOn: $autoReturn)
            } header: {
                Text("Session")
            } footer: {
                Text("While a session is active the keyboard dictates without opening this app, and the microphone indicator stays on. Return uses private iOS APIs and may not work on every iOS version; if it doesn't, the screen tells you to swipe back.")
            }

            Section("Developer") {
                Toggle("Save audio in Test Lab (.m4a)", isOn: $saveAudio)
                Toggle("Arm keyboard AFM probe", isOn: Binding(
                    get: { probeArmed },
                    set: { new in
                        probeArmed = new
                        if !AFMProbeArm.setArmed(new) { probeArmed = false }
                    }
                ))
                .accessibilityIdentifier("armAFMProbeToggle")
                Text("Diagnostic: the next time the keyboard opens while idle, it makes 10 Apple Intelligence calls from the keyboard process and logs whether they were rate-limited. " +
                     (AFMProbeResult.summary() ?? "No probe run yet.") +
                     " Latch the app first: engine Apple Intelligence, dictate once every 1–2 minutes for ~25 minutes until Diagnostics shows a rate limit, then arm this and open the keyboard. Needs the shared App Group (AltStore install).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    TestLabView()
                } label: {
                    Label("Test Lab", systemImage: "checklist")
                }
                NavigationLink {
                    PromptTestLabView()
                } label: {
                    Label("Prompt Test Lab", systemImage: "flask")
                }
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                .accessibilityIdentifier("diagnosticsLink")
            }
        }
        .navigationTitle("Settings")
        .onAppear { probeArmed = AFMProbeArm.isArmed }
    }
}

struct VocabularyEditor: View {
    @AppStorage(Prefs.vocabulary) private var vocabulary = Prefs.defaultVocabulary

    var body: some View {
        Form {
            Section {
                TextEditor(text: $vocabulary)
                    .frame(minHeight: 220)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } footer: {
                Text("One word or phrase per line (up to 100). Capitalize them the way they should be spelled, for example \"Stephen Kemp\".")
            }
            Button("Reset to defaults") { vocabulary = Prefs.defaultVocabulary }
        }
        .navigationTitle("Custom vocabulary")
    }
}
