import SwiftUI
import UniformTypeIdentifiers

/// Model manager: every onboard cleanup model with its size, state, and actions. The checkmark is the model
/// used for in-app (foreground) cleanup; keyboard dictation always uses the stock 1.5B on the CPU, whatever is
/// selected here. Used in Settings and the v4 onboarding sheet.
struct OnboardModelSection: View {
    @ObservedObject private var downloader = ModelDownloader.shared
    @AppStorage(Prefs.llmModel) private var modelID = LLMModel.defaultModel.rawValue
    @AppStorage(Prefs.allowCellularDownload) private var allowCellular = false
    @State private var importing = false
    @State private var pastedURLs: [String: String] = [:]
    var showsPicker = true

    var body: some View {
        ForEach(LLMModel.allCases) { model in
            modelRow(model)
        }
        Toggle("Allow cellular data", isOn: $allowCellular)
        Button("Import .gguf from Files") { importing = true }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .item]) { result in
                if case .success(let url) = result { downloader.importFile(url) }
            }
        Text("Keyboard dictation always uses the Qwen2.5 1.5B on the CPU (iOS bans GPU work in the background); the 4B models run only while the app is open. If the selected model isn't downloaded, cleanup falls back to the 1.5B, then to the rules. Imports and downloads are verified with SHA-256 before use; downloads can be paused and resumed.")
            .font(.caption)
            .foregroundStyle(Color.secondary)
    }

    @ViewBuilder private func modelRow(_ model: LLMModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                modelID = model.rawValue
                Task { await LlamaRunner.shared.unload() }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: modelID == model.rawValue ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(modelID == model.rawValue ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.title).foregroundStyle(Color.primary)
                        Text(model.detail).font(.caption).foregroundStyle(Color.secondary)
                    }
                    Spacer()
                    Text(model.sizeText).font(.caption).foregroundStyle(Color.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("model-" + model.rawValue)
            statusRow(model)
            buttons(model)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private func statusRow(_ model: LLMModel) -> some View {
        switch downloader.state(model) {
        case .missing:
            Label("Not downloaded.", systemImage: "arrow.down.circle").font(.callout)
        case .paused:
            Label("Paused. Resume continues where it stopped.", systemImage: "pause.circle").font(.callout)
        case .downloading(let f, let received):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: f)
                Text(progressText(model, f, received)).font(.caption)
            }
        case .verifying(let f):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: f)
                Text("Verifying checksum (SHA-256)…").font(.caption)
            }
        case .ready:
            Label(readyText, systemImage: "checkmark.circle.fill").foregroundStyle(Color.green).font(.callout)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(Color.orange).font(.callout)
        }
    }

    private var readyText: String {
        LlamaRunner.isCompiledIn ? "Ready (verified)" : "Downloaded, but this build has no llama.cpp (Simulator)"
    }

    private func progressText(_ model: LLMModel, _ f: Double, _ received: Int64) -> String {
        let got: String = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        let percent: String = String(Int(f * 100))
        return "Downloading " + got + " of " + model.sizeText + " (" + percent + "%)"
    }

    @ViewBuilder private func buttons(_ model: LLMModel) -> some View {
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
            if model.url != nil {
                Button("Download " + model.sizeText) { downloader.start(model, allowCellular: allowCellular) }
                    .accessibilityIdentifier("downloadModel")
            } else {
                // No public URL (Stephen's fine-tune): import from Files, or paste a URL he hosts himself.
                TextField("Paste a download URL for this model", text: urlBinding(model))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout)
                Button("Download from pasted URL") {
                    downloader.start(model, allowCellular: allowCellular, customURL: pastedURLs[model.rawValue] ?? "")
                }
                .disabled((pastedURLs[model.rawValue] ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("downloadModelFromURL")
            }
        }
    }

    private func urlBinding(_ model: LLMModel) -> Binding<String> {
        Binding(
            get: { pastedURLs[model.rawValue] ?? model.customURL ?? "" },
            set: { pastedURLs[model.rawValue] = $0 }
        )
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
                    Text("You can pause, resume, switch models, or delete them later in Settings > Cleanup model. Keyboard dictation always uses the 1.5B model on the CPU; a 4B model only runs while the app is open.")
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
