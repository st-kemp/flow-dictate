import SwiftUI
import UniformTypeIdentifiers

/// Download / progress / import / delete for the onboard cleanup model. Used in Settings and the v4 onboarding sheet.
struct OnboardModelSection: View {
    @ObservedObject private var downloader = ModelDownloader.shared
    @AppStorage(Prefs.llmModel) private var modelID = LLMModel.defaultModel.rawValue
    @AppStorage(Prefs.allowCellularDownload) private var allowCellular = false
    @State private var importing = false
    var showsPicker = true

    private var model: LLMModel { LLMModel(rawValue: modelID) ?? .defaultModel }

    var body: some View {
        if showsPicker {
            Picker("Model", selection: $modelID) {
                ForEach(LLMModel.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .onChange(of: modelID) { _, _ in Task { await LlamaRunner.shared.unload() } }
        }
        statusRow
            .accessibilityIdentifier("modelStatus")
        Toggle("Allow cellular data", isOn: $allowCellular)
        buttons
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
                if case .success(let url) = result { downloader.importFile(url) }
            }
    }

    @ViewBuilder private var statusRow: some View {
        switch downloader.state(model) {
        case .missing:
            Label(missingText, systemImage: "arrow.down.circle")
        case .paused:
            Label("Paused. Resume continues where it stopped.", systemImage: "pause.circle")
        case .downloading(let f, let received):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: f)
                Text(progressText(f, received)).font(.caption)
            }
        case .verifying(let f):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: f)
                Text("Verifying checksum (SHA-256)…").font(.caption)
            }
        case .ready:
            Label(readyText, systemImage: "checkmark.circle.fill").foregroundStyle(Color.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.orange)
        }
    }

    private var missingText: String {
        let size: String = model.sizeText
        return "Not downloaded (" + size + "). Rules are used until it is."
    }

    private var readyText: String {
        LlamaRunner.isCompiledIn ? "Ready (verified)" : "Downloaded, but this build has no llama.cpp (Simulator)"
    }

    private func progressText(_ f: Double, _ received: Int64) -> String {
        let got: String = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        let total: String = model.sizeText
        let percent: String = String(Int(f * 100))
        return "Downloading " + got + " of " + total + " (" + percent + "%)"
    }

    private var downloadTitle: String { "Download " + model.sizeText }

    @ViewBuilder private var buttons: some View {
        switch downloader.state(model) {
        case .downloading:
            Button("Pause download") { downloader.pause(model) }
        case .verifying:
            EmptyView()
        case .ready:
            Button("Delete model", role: .destructive) { downloader.delete(model) }
        case .paused:
            Button("Resume download") { downloader.start(model, allowCellular: allowCellular) }
                .accessibilityIdentifier("downloadModel")
            Button("Delete partial download", role: .destructive) { downloader.delete(model) }
        case .missing, .failed:
            Button(downloadTitle) { downloader.start(model, allowCellular: allowCellular) }
                .accessibilityIdentifier("downloadModel")
            Button("Import .gguf from Files") { importing = true }
        }
    }
}

/// Whisper mode model state (shown when a Whisper speech engine is selected).
struct WhisperModelSection: View {
    @ObservedObject private var store = WhisperStore.shared
    let variant: WhisperVariant

    private var downloadTitle: String { "Download " + variant.title }
    private func percentText(_ f: Double) -> String { "Downloading Whisper model (" + String(Int(f * 100)) + "%)" }

    var body: some View {
        switch store.state(variant) {
        case .missing:
            Button(downloadTitle) { Task { await store.download(variant) } }
        case .downloading(let f):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: f)
                Text(percentText(f)).font(.caption)
            }
        case .loading:
            Label("Loading Whisper model…", systemImage: "hourglass")
        case .ready:
            Label("Whisper model ready", systemImage: "checkmark.circle.fill").foregroundStyle(Color.green)
            Button("Delete Whisper model", role: .destructive) { store.delete(variant) }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.orange)
            Button("Retry download") { Task { await store.download(variant) } }
        }
    }
}

/// First launch of v4: offer the onboard model download.
struct OnboardingV4Sheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloader = ModelDownloader.shared

    private var isReady: Bool { downloader.state(LLMModel.selected) == .ready }

    private var sizeLine: String {
        let size: String = LLMModel.selected.sizeText
        return "It is a one-time download of about " + size + ". Wi-Fi is recommended. Until it finishes, the built-in rules clean up your text, so you can dictate right away."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Flow Dictate 4 cleans up your dictation with a small language model that runs entirely on this iPhone: nothing leaves the phone.")
                    Text(sizeLine)
                        .foregroundStyle(Color.secondary)
                }
                Section("On-device model") {
                    OnboardModelSection(showsPicker: true)
                }
                Section {
                    Text("You can pause, resume, switch to the smaller fast model, or delete it later in Settings > Cleanup model.")
                        .font(.footnote).foregroundStyle(Color.secondary)
                }
            }
            .navigationTitle("Welcome to v4")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isReady ? "Done" : "Later") { dismiss() }
                        .accessibilityIdentifier("onboardingDone")
                }
            }
        }
    }
}
