import SwiftUI
import UIKit

// MARK: - Model

struct TestLabPrompt: Codable, Identifiable, Hashable {
    /// Stable case id, golden-set style ("corr-003").
    let id: String
    let slug: String?
    let title: String
    let tags: [String]
    /// Exactly what to read aloud, spoken cues included ("um", "no wait", "new paragraph").
    let script: String
    /// The ideal cleaned output.
    let expected: String
    let benchId: String?
}

struct TestLabResult: Codable, Identifiable {
    var id: String
    var promptId: String
    var attempt: Int
    var recordedAt: Date
    var tags: [String]
    var script: String
    var expected: String
    var raw: String
    var rules: String
    var final: String
    var usedAI: Bool
    /// Engine whose text is "final": "rules", "apple-fm" (later "onboard-llm").
    var engine: String
    /// Every engine that ran on this recording (rules always; the AI engine when on).
    var engineOutputs: [EngineRun]
    var aiStatus: String
    var aiCleanupEnabled: Bool
    var spokenPunctuation: Bool
    var style: String
    var speechSeconds: Double
    var cleanupSeconds: Double
    /// "pass", "partial", "fail" or nil (not graded).
    var grade: String?
    var note: String
    /// Recognition settings in effect for this recording (Apple auto-punctuation, quiet-speech boost, ...).
    var settings: [String: String]?
    /// Saved audio of this recording (file name inside the test-lab-audio folder), when "Save audio" was on.
    var audioFile: String?
    /// The prompt's bench id ("bench-v2:N" maps to a golden-set case for the box eval: tools/testlab_to_eval.py).
    var benchId: String?
}

struct TestLabExport: Codable {
    var schemaVersion = 4
    var exportedAt: Date
    var app: [String: String]
    var device: [String: String]
    /// Settings at export time.
    var settings: [String: String]?
    var results: [TestLabResult]
}

enum BuildInfo {
    static var app: [String: String] {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "commit": (info["FDGitCommit"] as? String).flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 } ?? "local",
            "aiAvailable": LLMPolisher.isAvailable ? "yes" : "no",
            "aiAvailability": LLMPolisher.availabilityDescription,
            "onboardModel": LLMModel.selected.rawValue,
            "onboardModelReady": ModelFiles.readyURL(for: LLMModel.selected) != nil ? "yes" : "no",
            "keyboardModel": LLMModel.keyboardModel.rawValue,
            "keyboardModelReady": ModelFiles.readyURL(for: LLMModel.keyboardModel) != nil ? "yes" : "no",
            "llamaCompiled": LlamaRunner.isCompiledIn ? "yes" : "no",
            "whisperCompiled": WhisperSupport.isCompiledIn ? "yes" : "no",
        ]
    }

    /// Current recognition / cleanup settings.
    static var settings: [String: String] {
        [
            "appleAutoPunctuation": Prefs.bool(Prefs.autoPunctuation, default: false) ? "on" : "off",
            "boostQuietSpeech": Prefs.bool(Prefs.boostQuiet) ? "on" : "off",
            "voiceProcessing": Prefs.bool(Prefs.voiceProcessing, default: false) ? "on" : "off",
            "contextualStrings": String(Prefs.vocabularyWords.count),
            "sessionMinutes": String(Prefs.sessionLength),
            "cleanupEngine": Prefs.string(Prefs.cleanupEngine, default: CleanupEngines.defaultID),
            "speechEngine": Prefs.string(Prefs.speechEngine, default: SpeechEngines.defaultID),
            "saveAudio": Prefs.bool(Prefs.saveAudio, default: false) ? "on" : "off",
        ]
    }

    static var device: [String: String] {
        var system = utsname()
        uname(&system)
        let model = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return [
            "model": model,
            "systemName": UIDevice.current.systemName,
            "systemVersion": UIDevice.current.systemVersion,
            "locale": Locale.current.identifier,
        ]
    }
}

@MainActor
final class TestLabStore: ObservableObject {
    @Published private(set) var prompts: [TestLabPrompt] = []
    @Published var results: [TestLabResult] = [] {
        didSet { persist() }
    }

    static var resultsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("test-lab-results.json")
    }

    init() {
        if let url = Bundle.main.url(forResource: "TestLabScripts", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(ScriptFile.self, from: data) {
            prompts = file.prompts
        }
        if let data = try? Data(contentsOf: Self.resultsURL),
           let saved = try? Self.decoder.decode(TestLabExport.self, from: data) {
            results = saved.results
        }
    }

    private struct ScriptFile: Codable { let version: Int; let prompts: [TestLabPrompt] }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    func latest(for prompt: TestLabPrompt) -> TestLabResult? {
        results.last { $0.promptId == prompt.id }
    }

    func add(prompt: TestLabPrompt, from d: DictationController) {
        let attempt = results.filter { $0.promptId == prompt.id }.count + 1
        results.append(TestLabResult(
            id: UUID().uuidString, promptId: prompt.id, attempt: attempt, recordedAt: Date(), tags: prompt.tags,
            script: prompt.script, expected: prompt.expected, raw: d.lastRaw, rules: d.lastRulesText, final: d.finalText,
            usedAI: d.usedAIPolish, engine: d.lastEngine, engineOutputs: d.lastEngineRuns, aiStatus: d.lastAIStatus, aiCleanupEnabled: Prefs.bool(Prefs.aiPolish),
            spokenPunctuation: Prefs.bool(Prefs.spokenPunctuation), style: d.lastStyle.rawValue,
            speechSeconds: d.lastSpeechSeconds, cleanupSeconds: d.lastCleanupSeconds, grade: nil, note: "",
            settings: d.lastSettings.mapValues { "\($0)" }, audioFile: d.lastAudioFile, benchId: prompt.benchId
        ))
    }

    func update(_ id: String, grade: String?, note: String) {
        guard let i = results.firstIndex(where: { $0.id == id }) else { return }
        results[i].grade = grade
        results[i].note = note
    }

    func clear() { results = [] }

    var exportData: Data {
        let export = TestLabExport(exportedAt: Date(), app: BuildInfo.app, device: BuildInfo.device,
                                   settings: BuildInfo.settings, results: results)
        return (try? Self.encoder.encode(export)) ?? Data()
    }

    var summary: String {
        var lines = ["# Flow Dictate Test Lab results", ""]
        let app = BuildInfo.app, device = BuildInfo.device
        lines.append("App \(app["version"] ?? "") (\(app["build"] ?? "")), commit \(app["commit"] ?? ""), AI: \(app["aiAvailable"] ?? "")")
        lines.append("Device \(device["model"] ?? "") · \(device["systemName"] ?? "") \(device["systemVersion"] ?? "")")
        let graded = results.compactMap(\.grade)
        lines.append("\(results.count) recordings · pass \(graded.filter { $0 == "pass" }.count), partial \(graded.filter { $0 == "partial" }.count), fail \(graded.filter { $0 == "fail" }.count)")
        for r in results {
            lines.append("")
            lines.append("## \(r.promptId) (attempt \(r.attempt)) · \(r.grade ?? "not graded") · style \(r.style) · engine \(r.engine)")
            lines.append("Tags: \(r.tags.joined(separator: ", "))")
            if let st = r.settings, !st.isEmpty {
                lines.append("Settings: " + st.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
            }
            if let a = r.audioFile { lines.append("Audio: \(a)") }
            lines.append("Speech \(String(format: "%.1f", r.speechSeconds)) s, cleanup \(String(format: "%.1f", r.cleanupSeconds)) s · \(r.aiStatus)")
            lines.append("Script: \(r.script)")
            lines.append("Raw: \(r.raw)")
            lines.append("Rules: \(r.rules)")
            lines.append("Final:\n\(r.final)")
            lines.append("Expected:\n\(r.expected)")
            if !r.note.isEmpty { lines.append("Note: \(r.note)") }
        }
        return lines.joined(separator: "\n")
    }

    /// Writes the JSON and the summary to temporary files for the share sheet.
    func exportFiles() -> [URL] {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = FileManager.default.temporaryDirectory
        let json = dir.appendingPathComponent("FlowDictate-TestLab-\(stamp).json")
        let md = dir.appendingPathComponent("FlowDictate-TestLab-\(stamp).md")
        try? exportData.write(to: json)
        try? summary.data(using: .utf8)?.write(to: md)
        return [json, md]
    }

    static var audioDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("test-lab-audio")
    }

    /// The .m4a for the next recording of this prompt, when "Save audio" is on.
    func nextAudioURL(for prompt: TestLabPrompt) -> URL? {
        guard Prefs.bool(Prefs.saveAudio, default: false) else { return nil }
        let attempt = results.filter { $0.promptId == prompt.id }.count + 1
        return Self.audioDirectory.appendingPathComponent("\(prompt.id)-\(attempt).m4a")
    }

    var audioURLs: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: Self.audioDirectory, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "m4a" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func persist() {
        try? exportData.write(to: Self.resultsURL, options: .atomic)
    }
}

// MARK: - Views

struct TestLabView: View {
    @EnvironmentObject private var dictation: DictationController
    @StateObject private var lab = TestLabStore()
    @AppStorage(Prefs.aiPolish) private var aiPolish = true
    @AppStorage(Prefs.saveAudio) private var saveAudio = false
    /// Which Qwen model the on-device engine runs in the lab (same selection as Settings; switch and re-record
    /// the same prompt to compare, e.g. fine-tuned 4B vs stock 1.5B). Each result's engine detail records it.
    @AppStorage(Prefs.llmModel) private var modelID = LLMModel.defaultModel.rawValue
    @State private var index = 0
    @State private var waitingForResult = false
    @State private var exportURLs: [URL] = []
    @State private var showClearConfirm = false
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if lab.prompts.isEmpty {
                    Text("No test scripts found in the app bundle.")
                } else {
                    progressHeader
                    scriptCard(lab.prompts[index])
                    recordButton
                    if let message = dictation.errorMessage {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.red).font(.callout)
                    }
                    if let result = lab.latest(for: lab.prompts[index]) {
                        ResultCard(result: result) { grade, note in lab.update(result.id, grade: grade, note: note) }
                            .id(result.id)
                    }
                    navButtons
                    Divider()
                    exportSection
                }
            }
            .padding()
        }
        .navigationTitle("Test Lab")
        .onAppear { dictation.deliversResults = false }
        .onDisappear { dictation.deliversResults = true }
        .onChange(of: dictation.resultCounter) { _, _ in
            guard waitingForResult, !lab.prompts.isEmpty else { return }
            waitingForResult = false
            lab.add(prompt: lab.prompts[index], from: dictation)
        }
    }

    private var progressHeader: some View {
        let done = Set(lab.results.map(\.promptId)).count
        return VStack(alignment: .leading, spacing: 4) {
            Text("Prompt \(index + 1) of \(lab.prompts.count) · \(done) recorded")
                .font(.caption).foregroundStyle(Color.secondary)
            Text("Style: \(StyleStore.current.title) · AI cleanup \(aiPolish ? "on" : "off") · Apple punctuation \(Prefs.bool(Prefs.autoPunctuation, default: false) ? "on" : "off") · quiet boost \(Prefs.bool(Prefs.boostQuiet) ? "on" : "off")")
                .font(.caption).foregroundStyle(Color.secondary)
            Toggle("Save audio of each recording (.m4a)", isOn: $saveAudio)
                .font(.caption)
                .accessibilityIdentifier("labSaveAudio")
            Picker("On-device model", selection: $modelID) {
                ForEach(LLMModel.allCases) { model in
                    Text(model.title + (ModelFiles.readyURL(for: model) == nil ? " (not downloaded)" : "")).tag(model.rawValue)
                }
            }
            .font(.caption)
            .accessibilityIdentifier("labModelPicker")
            .onChange(of: modelID) { _, _ in Task { await LlamaRunner.shared.unload() } }
            Text("The on-device engine runs the model above (4B on the GPU while the app is open). Switch it and re-record the same prompt to compare models; the export records which model produced each result.")
                .font(.caption).foregroundStyle(Color.secondary)
        }
    }

    private func scriptCard(_ prompt: TestLabPrompt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(prompt.title).font(.headline)
            Text(prompt.tags.joined(separator: " · ")).font(.caption).foregroundStyle(Color.secondary)
            Text("Read this aloud:").font(.caption.bold()).foregroundStyle(Color.secondary)
            Text(prompt.script)
                .font(.system(size: 26, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            DisclosureGroup("Expected result") {
                Text(prompt.expected).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.callout)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var recordButton: some View {
        let listening = dictation.phase == .listening
        let processing = dictation.phase == .processing
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if listening {
                    waitingForResult = true
                    Task { await dictation.stopListening() }
                } else {
                    dictation.pendingAudioURL = lab.nextAudioURL(for: lab.prompts[index])
                    Task { await dictation.startListening() }
                }
            } label: {
                Label(processing ? "Cleaning up…" : listening ? "Stop" : "Record",
                      systemImage: listening ? "stop.fill" : "mic.fill")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.borderedProminent)
            .tint(listening ? Color.red : Color.accentColor)
            .disabled(processing)
            .accessibilityIdentifier("labRecord")
            if listening {
                Text(dictation.liveText.isEmpty ? "Listening…" : dictation.liveText)
                    .font(.callout).foregroundStyle(Color.secondary)
            }
        }
    }

    private var navButtons: some View {
        HStack {
            Button { index = max(0, index - 1) } label: { Label("Previous", systemImage: "chevron.left") }
                .disabled(index == 0 || dictation.phase == .listening)
            Spacer()
            Menu("Jump to") {
                ForEach(Array(lab.prompts.enumerated()), id: \.offset) { i, p in
                    Button((lab.latest(for: p) == nil ? "" : "✓ ") + "\(i + 1). \(p.title)") { index = i }
                }
            }
            Spacer()
            Button { index = min(lab.prompts.count - 1, index + 1) } label: { Label("Next", systemImage: "chevron.right") }
                .disabled(index >= lab.prompts.count - 1 || dictation.phase == .listening)
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Results (\(lab.results.count))").font(.headline)
            Text("Saved in Files › On My iPhone › Flow Dictate › test-lab-results.json")
                .font(.caption).foregroundStyle(Color.secondary)
            if exportURLs.isEmpty {
                Button { exportURLs = lab.exportFiles() } label: {
                    Label("Prepare export", systemImage: "square.and.arrow.up")
                }
                .disabled(lab.results.isEmpty)
            } else {
                ShareLink(items: exportURLs) {
                    Label("Export results (JSON + summary)", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("labExport")
            }
            if !lab.audioURLs.isEmpty {
                ShareLink(items: lab.audioURLs) {
                    Label("Export audio (\(lab.audioURLs.count) files)", systemImage: "waveform")
                }
            }
            Button {
                UIPasteboard.general.string = String(data: lab.exportData, encoding: .utf8)
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy results to clipboard", systemImage: "doc.on.doc")
            }
            .disabled(lab.results.isEmpty)
            Button(role: .destructive) { showClearConfirm = true } label: {
                Label("Clear results", systemImage: "trash")
            }
            .disabled(lab.results.isEmpty)
            .confirmationDialog("Delete all Test Lab results?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { lab.clear(); exportURLs = [] }
            }
        }
        .onChange(of: lab.results.count) { _, _ in exportURLs = []; copied = false }
    }
}

private struct ResultCard: View {
    let result: TestLabResult
    let onGrade: (String?, String) -> Void
    @State private var grade: String?
    @State private var note = ""

    init(result: TestLabResult, onGrade: @escaping (String?, String) -> Void) {
        self.result = result
        self.onGrade = onGrade
        _grade = State(initialValue: result.grade)
        _note = State(initialValue: result.note)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Attempt \(result.attempt) · \(CleanupEngines.engine(id: result.engine)?.displayName ?? result.engine) · \(result.style)")
                .font(.caption.bold())
            CompareBlock(title: "Final", text: result.final)
            CompareBlock(title: "Raw transcript", text: result.raw)
            CompareBlock(title: "Rules only", text: result.rules)
            if let st = result.settings, !st.isEmpty {
                Text(st.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(Color.secondary)
            }
            Text(String(format: "Speech %.1f s · cleanup %.1f s · ", result.speechSeconds, result.cleanupSeconds) + result.aiStatus)
                .font(.caption).foregroundStyle(Color.secondary)
            Picker("Grade", selection: $grade) {
                Text("Not graded").tag(String?.none)
                Text("Pass").tag(String?.some("pass"))
                Text("Partial").tag(String?.some("partial"))
                Text("Fail").tag(String?.some("fail"))
            }
            .pickerStyle(.segmented)
            TextField("Note (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onChange(of: grade) { _, g in onGrade(g, note) }
        .onChange(of: note) { _, n in onGrade(grade, n) }
    }
}
