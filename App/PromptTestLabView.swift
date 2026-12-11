import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Prompt Test Lab: runs the selected Apple Intelligence prompts (built-ins and custom prompts
/// loaded in the lab) over the same ~30 test dictations and ranks the outputs, so the prompt and
/// its examples can be iterated on with measurements instead of vibes. Everything runs in the
/// foreground of this app (foreground Apple Intelligence calls are unlimited; backgrounded calls
/// are rate-limited), one call at a time, each cell capped at 15 s.
struct PromptTestLabView: View {
    @StateObject private var lab = PromptTestLabStore()
    @ObservedObject private var customs = CustomPromptStore.shared
    @State private var exportURLs: [URL] = []
    @State private var showClearConfirm = false
    @State private var copied = false
    @State private var importing = false
    @State private var importMessage: String?
    @State private var customExportURL: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                infoCard
                if lab.cases.isEmpty {
                    Text("No test cases found in the app bundle.")
                } else if !lab.isAvailable {
                    Text(LLMPolisher.availabilityDescription)
                        .font(.callout)
                } else {
                    runCard
                    promptsCard
                    customPromptsCard
                    if let run = lab.latestRun {
                        leaderboardCard(run)
                    }
                    caseBrowser
                    Divider()
                    exportSection
                }
            }
            .padding()
        }
        .navigationTitle("Prompt Test Lab")
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Test set v\(lab.testSetVersion) · \(lab.cases.count) cases · \(lab.allLabPrompts.count) prompts (\(lab.selectedPrompts.count) selected)")
                .font(.headline)
            Text(lab.categoryCounts.map { "\($0.0): \($0.1)" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Color.secondary)
            Text("Runs each selected prompt over every case through the real cleanup path (model + validator + PostPolish), " +
                 "with the current writing style and no custom vocabulary, so runs stay comparable. A custom prompt named " +
                 "\"targeted:<caseId>\" (e.g. \"targeted:blurt-01\") runs only on that one case. The selected prompts are " +
                 "\(lab.plannedCellCount) calls — keep Flow Dictate open until the run finishes.")
                .font(.caption).foregroundStyle(Color.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var runCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if lab.isRunning {
                ProgressView(value: Double(lab.completedCells), total: Double(max(1, lab.totalCells)))
                Text("\(lab.currentPrompt) · case \(lab.currentCaseIndex) of \(lab.cases.count) · \(lab.completedCells) of \(lab.totalCells) cells")
                    .font(.caption).foregroundStyle(Color.secondary)
                Button(role: .destructive) { lab.cancelRun() } label: {
                    Label("Cancel run", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("promptLabCancel")
            } else {
                Button { lab.startRun() } label: {
                    Label("Run selected prompts", systemImage: "play.fill")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
                .disabled(lab.selectedPrompts.isEmpty)
                .accessibilityIdentifier("promptLabRun")
                Text(lab.selectedPrompts.isEmpty
                     ? "Select at least one prompt below to run."
                     : "Runs the selected prompts (\(lab.plannedCellCount) calls), one at a time. Results are saved on this phone and can be exported below.")
                    .font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    /// Which prompts participate in a run. Custom prompts are unchecked by default, so a run never
    /// balloons silently — each extra prompt is +30 AFM calls.
    private var promptsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompts to run").font(.headline)
            HStack {
                Button("All") { lab.selectAll() }
                Button("Built-ins only") { lab.selectBuiltInsOnly() }
                Button("Customs only") { lab.selectCustomsOnly() }
            }
            .buttonStyle(.bordered)
            .disabled(lab.isRunning)
            ForEach(lab.allLabPrompts) { prompt in
                Toggle(isOn: Binding(
                    get: { lab.selectedPromptIds.contains(prompt.id) },
                    set: { lab.setSelected(prompt, $0) }
                )) {
                    HStack {
                        Text(prompt.title)
                        if prompt.isCustom {
                            Text("custom")
                                .font(.caption).foregroundStyle(Color.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .disabled(lab.isRunning)
            }
            Text("\(lab.selectedPrompts.count) selected · \(lab.plannedCellCount) calls per run (targeted:<caseId> prompts run on one case each)")
                .font(.caption).foregroundStyle(Color.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    /// Load, edit and share custom prompts. Import accepts JSON ({name, instructions} array or a
    /// single object) or a .txt/.md file (one prompt per file, named after the file). Export shares
    /// the same JSON schema, so an exported file can be imported again as-is.
    private var customPromptsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Custom prompts").font(.headline)
            Text("Your own prompts, loaded without an app update. They run in the lab exactly like the built-ins, and a winner can become the active cleanup prompt in Settings › Cleanup.")
                .font(.caption).foregroundStyle(Color.secondary)
            if customs.prompts.isEmpty {
                Text("No custom prompts yet.")
                    .font(.callout).foregroundStyle(Color.secondary)
            } else {
                ForEach(customs.prompts) { prompt in
                    NavigationLink {
                        CustomPromptEditorView(prompt: prompt)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(prompt.name).font(.callout)
                                Text("modified \(prompt.modifiedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.caption).foregroundStyle(Color.secondary)
                            }
                            Spacer()
                            Text("Edit").font(.caption).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
            HStack {
                Button { importing = true } label: {
                    Label("Import…", systemImage: "square.and.arrow.down")
                }
                NavigationLink {
                    CustomPromptEditorView(prompt: nil)
                } label: {
                    Label("New prompt", systemImage: "plus")
                }
                if let url = customExportURL {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button { customExportURL = customs.exportFile() } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .disabled(customs.prompts.isEmpty)
                }
            }
            .buttonStyle(.bordered)
            if let message = importMessage {
                Text(message).font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importContentTypes) { result in
            switch result {
            case .success(let url):
                importMessage = customs.importFile(url).message
                customExportURL = nil
            case .failure(let error):
                importMessage = "Import failed: \(error.localizedDescription)"
            }
        }
        .onChange(of: customs.prompts.count) { _, _ in customExportURL = nil }
    }

    /// JSON prompts, plain text, and Markdown (.md files are plain text, but list the type
    /// explicitly so they show up in the picker).
    private static var importContentTypes: [UTType] {
        var types: [UTType] = [.json, .plainText]
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        return types
    }

    private func leaderboardCard(_ run: PromptTestRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Leaderboard — \(run.startedAt.formatted(date: .abbreviated, time: .shortened))\(run.cancelled ? " (cancelled)" : "")")
                .font(.headline)
            Text("Ranked by mean token F1; exact match counts formatting as well as wording.")
                .font(.caption).foregroundStyle(Color.secondary)
            ForEach(Array(lab.leaderboard(for: run).enumerated()), id: \.element.id) { index, score in
                HStack {
                    Text("\(index + 1).").font(.headline).frame(width: 28, alignment: .leading)
                    Text(score.title).font(.callout)
                    if score.isCustom {
                        Text("custom")
                            .font(.caption).foregroundStyle(Color.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
                    Spacer()
                    Text("F1 \(String(format: "%.1f", score.meanF1 * 100))% · exact \(score.exactCount)/\(score.cells)")
                        .font(.callout.monospacedDigit())
                    if score.failures > 0 {
                        Text("· \(score.failures) failed").font(.caption).foregroundStyle(Color.red)
                    }
                }
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var caseBrowser: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cases (\(lab.cases.count))").font(.headline)
            Text("Tap a case to compare all prompts' outputs side by side.")
                .font(.caption).foregroundStyle(Color.secondary)
            ForEach(lab.cases) { testCase in
                NavigationLink {
                    PromptCaseDetailView(testCase: testCase, run: lab.latestRun, lab: lab)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(testCase.id).font(.callout.bold())
                            Text(testCase.category).font(.caption).foregroundStyle(Color.secondary)
                        }
                        Spacer()
                        if let run = lab.latestRun {
                            let cells = lab.cells(for: run, caseId: testCase.id)
                            if !cells.isEmpty {
                                Text("mean F1 \(String(format: "%.0f", cells.map(\.f1).reduce(0, +) / Double(cells.count) * 100))%")
                                    .font(.caption).foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Results (\(lab.runs.count) runs)").font(.headline)
            Text("Saved in Files › On My iPhone › Flow Dictate › prompt-test-lab-results.json")
                .font(.caption).foregroundStyle(Color.secondary)
            if exportURLs.isEmpty {
                Button { exportURLs = lab.exportFiles() } label: {
                    Label("Prepare export", systemImage: "square.and.arrow.up")
                }
                .disabled(lab.runs.isEmpty)
            } else {
                ShareLink(items: exportURLs) {
                    Label("Export results (JSON + summary)", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("promptLabExport")
            }
            Button {
                UIPasteboard.general.string = String(data: lab.exportData, encoding: .utf8)
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy results to clipboard", systemImage: "doc.on.doc")
            }
            .disabled(lab.runs.isEmpty)
            Button(role: .destructive) { showClearConfirm = true } label: {
                Label("Clear results", systemImage: "trash")
            }
            .disabled(lab.runs.isEmpty)
            .confirmationDialog("Delete all Prompt Test Lab results?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { lab.clear(); exportURLs = [] }
            }
        }
        .onChange(of: lab.runs.count) { _, _ in exportURLs = []; copied = false }
    }
}

private struct PromptCaseDetailView: View {
    let testCase: PromptTestCase
    let run: PromptTestRun?
    let lab: PromptTestLabStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(testCase.id) · \(testCase.category)").font(.headline)
                    Text("Raw transcript").font(.caption.bold()).foregroundStyle(Color.secondary)
                    Text(testCase.raw).font(.callout).textSelection(.enabled)
                    Text("Expected").font(.caption.bold()).foregroundStyle(Color.secondary)
                    Text(testCase.expected).font(.callout).textSelection(.enabled)
                }
                .padding()
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

                if let run {
                    let cells = lab.cells(for: run, caseId: testCase.id)
                    if cells.isEmpty {
                        Text("This run has no results for this case yet.")
                    }
                    ForEach(cells, id: \.variant) { cell in
                        variantCard(cell)
                    }
                } else {
                    Text("No runs yet — run the selected prompts to see the outputs here.")
                        .font(.callout).foregroundStyle(Color.secondary)
                }
            }
            .padding()
        }
        .navigationTitle(testCase.id)
    }

    private func variantCard(_ cell: PromptCellResult) -> some View {
        let title = lab.title(for: cell.variant, in: run)
        let isCustom = run?.promptSnapshots.first(where: { $0.id == cell.variant })?.isCustom
            ?? lab.allLabPrompts.first(where: { $0.id == cell.variant })?.isCustom
            ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                if isCustom {
                    Text("custom")
                        .font(.caption).foregroundStyle(Color.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                Spacer()
                if cell.exactMatch {
                    Text("exact").font(.caption.bold()).foregroundStyle(Color.green)
                }
                Text("F1 \(String(format: "%.0f", cell.f1 * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(Color.secondary)
            }
            if let final = cell.final {
                Text(final).font(.callout).textSelection(.enabled)
            } else {
                Text("No output: \(cell.status)").font(.callout).foregroundStyle(Color.red)
            }
            DisclosureGroup("Raw model output") {
                if let raw = cell.raw {
                    Text(raw).font(.callout).textSelection(.enabled)
                } else {
                    Text("No model output recorded (\(cell.status)).").font(.callout).foregroundStyle(Color.secondary)
                }
            }
            .font(.callout)
            Text("\(String(format: "%.1f", cell.seconds)) s · \(cell.status)")
                .font(.caption).foregroundStyle(Color.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
