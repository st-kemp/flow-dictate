import SwiftUI
import UIKit

/// Prompt Test Lab: runs every Apple Intelligence prompt variant over the same ~30 test dictations
/// and ranks the outputs, so the prompt and its examples can be iterated on with measurements instead
/// of vibes. Everything runs in the foreground of this app (foreground Apple Intelligence calls are
/// unlimited; backgrounded calls are rate-limited), one call at a time, each cell capped at 15 s.
struct PromptTestLabView: View {
    @StateObject private var lab = PromptTestLabStore()
    @State private var exportURLs: [URL] = []
    @State private var showClearConfirm = false
    @State private var copied = false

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
            Text("Test set v\(lab.testSetVersion) · \(lab.cases.count) cases · \(ApplePromptVariant.allCases.count) variants")
                .font(.headline)
            Text(lab.categoryCounts.map { "\($0.0): \($0.1)" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Color.secondary)
            Text("Runs every variant over every case through the real cleanup path (model + validator + PostPolish), " +
                 "with the current writing style and no custom vocabulary, so runs stay comparable. A full run is " +
                 "\(lab.cases.count * ApplePromptVariant.allCases.count) calls and takes a few minutes — keep Flow Dictate open until it finishes.")
                .font(.caption).foregroundStyle(Color.secondary)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var runCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if lab.isRunning {
                ProgressView(value: Double(lab.completedCells), total: Double(max(1, lab.totalCells)))
                Text("\(lab.currentVariant) · case \(lab.currentCaseIndex) of \(lab.cases.count) · \(lab.completedCells) of \(lab.totalCells) cells")
                    .font(.caption).foregroundStyle(Color.secondary)
                Button(role: .destructive) { lab.cancelRun() } label: {
                    Label("Cancel run", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("promptLabCancel")
            } else {
                Button { lab.startRun() } label: {
                    Label("Run all variants", systemImage: "play.fill")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("promptLabRun")
                Text("Runs each variant over all \(lab.cases.count) cases, one call at a time. Results are saved on this phone and can be exported below.")
                    .font(.caption).foregroundStyle(Color.secondary)
            }
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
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
                    Text(score.variant.title).font(.callout)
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
            Text("Tap a case to compare all variants' outputs side by side.")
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
                    Text("No runs yet — run all variants to see the outputs here.")
                        .font(.callout).foregroundStyle(Color.secondary)
                }
            }
            .padding()
        }
        .navigationTitle(testCase.id)
    }

    private func variantCard(_ cell: PromptCellResult) -> some View {
        let title = ApplePromptVariant(rawValue: cell.variant)?.title ?? cell.variant
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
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
