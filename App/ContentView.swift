import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var dictation: DictationController
    @AppStorage(Prefs.aiPolish) private var aiPolish = true
    @AppStorage(Prefs.spokenPunctuation) private var spokenPunctuation = true
    @State private var copied = false
    @State private var tryText = ""
    @State private var style = StyleStore.current
    @State private var showRaw = false
    /// The latest persisted result (LatestResultStore), for the manual Copy fallback.
    @State private var latestResult: LatestResultStore.Entry?
    @State private var copiedFallback = false
    @AppStorage("onboardedV4") private var onboardedV4 = false
    @State private var showOnboarding = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    transcript
                    recordButton
                    sessionBar
                    copyFallback
                    tryField
                    if let message = dictation.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(Color.red)
                    }
                    if dictation.isNotRecording && !dictation.finalText.isEmpty {
                        returnHint
                        comparison
                    }
                    settings
                    SetupGuide()
                }
                .padding()
            }
            .navigationTitle("Flow Dictate")
        }
        .onChange(of: dictation.finalText) { _, _ in copied = false }
        .onChange(of: dictation.resultCounter) { _, _ in
            latestResult = LatestResultStore.load()
            copiedFallback = false
        }
        .onAppear {
            latestResult = LatestResultStore.load()
            #if !targetEnvironment(simulator)
            // Once, on the first launch of v4: offer the onboard model download (not in the Simulator, which has no
            // llama.cpp, and not during the self test).
            if !onboardedV4, !SelfTestRunner.isRequested, ModelFiles.readyURL(for: LLMModel.selected) == nil, !dictation.showHandoff {
                showOnboarding = true
            }
            #endif
        }
        .sheet(isPresented: $showOnboarding, onDismiss: { onboardedV4 = true }) {
            OnboardingV4Sheet()
        }
    }

    private var displayText: String {
        if dictation.isNotRecording && !dictation.finalText.isEmpty { return dictation.finalText }
        return dictation.liveText
    }

    private var headerTitle: String {
        switch dictation.phase {
        case .listening: return "Listening… you can switch apps, it keeps going"
        case .processing: return "Cleaning up…"
        case .idle, .ready:
            if dictation.finalText.isEmpty { return dictation.phase == .ready ? "Session active · tap Dictate on the keyboard" : "Ready" }
            if !dictation.lastFallbackNote.isEmpty { return "Cleaned up: " + dictation.lastFallbackNote }
            if dictation.usedAIPolish { return dictation.lastEngine == "apple-fm" ? "Cleaned up with Apple Intelligence" : "Cleaned up with the on-device model" }
            return "Cleaned up"
        }
    }

    private var transcript: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(headerTitle)
                .font(.caption)
                .foregroundStyle(Color.secondary)
            Text(displayText.isEmpty ? "Tap Dictate and start talking." : displayText)
                .font(.title3)
                .foregroundStyle(displayText.isEmpty ? Color.secondary : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
                .textSelection(.enabled)
            if dictation.phase == .listening {
                Text("\(Self.wordCount(dictation.liveText)) words so far")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            if dictation.isNotRecording && !dictation.lastRaw.isEmpty {
                DisclosureGroup(isExpanded: $showRaw) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dictation.lastRaw)
                            .font(.callout)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(dictation.lastAIStatus)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                    .padding(.top, 4)
                } label: {
                    Text("Show raw · heard \(Self.wordCount(dictation.lastRaw)) words, kept \(Self.wordCount(dictation.finalText))")
                        .font(.caption)
                }
                .accessibilityIdentifier("showRaw")
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var recordButton: some View {
        let listening = dictation.phase == .listening
        return Button {
            dictation.toggle()
        } label: {
            Label(listening ? "Stop" : "Dictate", systemImage: listening ? "stop.fill" : "mic.fill")
                .font(.title2.bold())
                .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.borderedProminent)
        .tint(listening ? Color.red : Color.accentColor)
        .disabled(dictation.phase == .processing)
        if dictation.phase == .processing {
            Button("Use basic cleanup now") { dictation.useBasicCleanupNow() }
                .font(.callout)
                .padding(.top, 6)
                .accessibilityIdentifier("useBasicCleanup")
        }
    }

    @ViewBuilder
    private var sessionBar: some View {
        if dictation.isSessionActive, let end = dictation.sessionEndsAt {
            HStack {
                Label {
                    Text("Session active until ") + Text(end, style: .time)
                } icon: {
                    Image(systemName: "waveform")
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
                Spacer()
                if dictation.phase == .ready {
                    Button("End session") { Task { await dictation.endSession() } }
                        .font(.caption)
                }
            }
        }
    }

    /// Manual fallback only, NOT the goal: the keyboard normally inserts the cleaned text itself. Shown when a
    /// fresh result exists that the keyboard has not confirmed inserting, and the on-screen transcript doesn't
    /// already show it (e.g. the app was reopened after a backgrounded dictation whose clipboard write iOS
    /// dropped). Copies with the result marker, so the keyboard can still auto-insert it when you switch back.
    @ViewBuilder
    private var copyFallback: some View {
        if let result = latestResult, result.age < 900,
           result.id != dictation.lastConfirmedInsertedID,
           dictation.finalText.isEmpty || dictation.finalText != result.text {
            VStack(alignment: .leading, spacing: 10) {
                Label("Cleaned text ready — it didn't reach the keyboard yet", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(Color.orange)
                Text(result.text)
                    .font(.callout)
                    .lineLimit(3)
                    .textSelection(.enabled)
                Button {
                    // Explicit deliver-to-keyboard action: the user tapped Copy so this text should insert
                    // when they switch back, so the clipboard marker carries the keyboard origin.
                    PasteboardHandoff.write(text: result.text, id: result.id, fromKeyboard: true)
                    copiedFallback = true
                } label: {
                    Label(copiedFallback ? "Copied — switch back and it should insert, or paste" : "Copy cleaned text",
                          systemImage: "doc.on.doc.fill")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("copyCleanedText")
                Text("Fallback only — the keyboard normally inserts this itself. If it keeps failing, check Diagnostics.")
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    /// A place to try the Flow keyboard without leaving the app.
    private var tryField: some View {
        TextField("Try the keyboard here: tap, then 🌐 to switch to Flow", text: $tryText, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("tryField")
    }

    private var returnHint: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Copied and ready to insert", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(Color.green)
            Text("Go back by tapping the ◀︎ app name at the top-left of the status bar (or swipe right along the bottom edge). The Flow keyboard inserts the text automatically, or tap Insert last (keyboard menu) or paste.")
                .font(.callout)
            Button {
                UIPasteboard.general.string = dictation.finalText
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy again", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    /// Raw transcript vs cleaned text for the last dictation.
    private var comparison: some View {
        DisclosureGroup("Compare with raw transcript") {
            VStack(alignment: .leading, spacing: 10) {
                CompareBlock(title: "Raw transcript", text: dictation.lastRaw)
                CompareBlock(title: "Rules only", text: dictation.lastRulesText)
                Text(dictation.lastAIStatus)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                NavigationLink("Try it on the Test cleanup screen") {
                    CleanupLabView(initialRaw: dictation.lastRaw)
                }
                .font(.callout)
            }
            .padding(.top, 6)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).count
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("AI cleanup (Apple Intelligence)", isOn: $aiPolish)
            Picker("Style", selection: $style) {
                ForEach(WritingStyle.allCases) { s in Text(s.title).tag(s) }
            }
            .onChange(of: style) { _, newValue in StyleStore.current = newValue }
            .onAppear { style = StyleStore.current }
            Text(LLMPolisher.availabilityDescription)
                .font(.caption)
                .foregroundStyle(Color.secondary)
            Toggle("Spoken punctuation (\"comma\", \"new line\")", isOn: $spokenPunctuation)
            NavigationLink {
                CleanupLabView(initialRaw: dictation.lastRaw)
            } label: {
                Label("Test cleanup", systemImage: "wand.and.stars")
            }
            NavigationLink {
                HistoryView()
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("historyLink")
            NavigationLink {
                SettingsView()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .accessibilityIdentifier("settingsLink")
            NavigationLink {
                TestLabView()
            } label: {
                Label("Developer · Test Lab", systemImage: "checklist")
            }
            .accessibilityIdentifier("testLabLink")
            NavigationLink {
                DiagnosticsView()
            } label: {
                Label("Developer · Diagnostics", systemImage: "stethoscope")
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct SetupGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Set up the keyboard").font(.headline)
            Text("1. Settings › General › Keyboard › Keyboards › Add New Keyboard › Flow.")
            Text("2. Tap Flow and turn on Allow Full Access (iOS 26 needs it to open this app, and for the clipboard fallback).")
            Text("3. In any app, hold or tap 🌐 to switch to Flow, then tap the white waveform button. The first time, this app opens and starts a session: tap ◀︎ at the top-left to go back.")
            Text("4. While the session is active, the waveform button starts and stops recording right in the keyboard, and the cleaned text is typed in for you.")
        }
        .font(.callout)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
