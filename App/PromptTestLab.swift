import Foundation
import FlowCleanup
import SwiftUI

// MARK: - Test set

/// One Prompt Test Lab case: a raw transcript as the recognizer would deliver it (lowercase, unpunctuated,
/// with ums and mishearings) and the clean text the prompt should produce. Bundled as
/// PromptTestCases.json; every case is synthetic and verified new against the golden dev + held-out sets
/// and against the prompts' own few-shot examples (no exact raw match, no Jaccard >= 0.7 on word sets).
struct PromptTestCase: Codable, Identifiable, Hashable {
    let id: String
    let category: String
    let raw: String
    let expected: String
}

private struct PromptTestFile: Codable {
    let version: Int
    let cases: [PromptTestCase]
}

// MARK: - Lab prompts (built-ins + customs)

/// One prompt that can run in the lab: a built-in variant or a custom prompt loaded in the lab.
/// `id` is the built-in rawValue, or "custom:<uuid>" — the same string stored in
/// PromptCellResult.variant and PromptTestRun.variants, so old runs still resolve.
struct LabPrompt: Identifiable, Hashable {
    let id: String
    let title: String
    let isCustom: Bool
    let instructions: String
    let instructionsHash: String

    static func builtIn(_ variant: ApplePromptVariant) -> LabPrompt {
        LabPrompt(id: variant.rawValue, title: variant.title, isCustom: false,
                  instructions: variant.instructions,
                  instructionsHash: CustomPromptStore.instructionsHash(variant.instructions))
    }

    static func custom(_ prompt: CustomPrompt) -> LabPrompt {
        LabPrompt(id: "custom:" + prompt.id.uuidString, title: prompt.name, isCustom: true,
                  instructions: prompt.instructions,
                  instructionsHash: CustomPromptStore.instructionsHash(prompt.instructions))
    }

    /// Targeted-run convention: a custom prompt named exactly "targeted:<caseId>" (e.g. "targeted:blurt-01")
    /// runs ONLY on that case. This is how a pack of per-case targeted prompts (one per lab case, written
    /// from that case's raw transcript) is evaluated in 96 cells instead of 96 x 96. Any other title runs
    /// over every case, as before.
    var targetedCaseId: String? {
        guard isCustom, title.hasPrefix("targeted:") else { return nil }
        let caseId = String(title.dropFirst("targeted:".count)).trimmingCharacters(in: .whitespaces)
        return caseId.isEmpty ? nil : caseId
    }
}

/// What a run recorded about each prompt it ran, so a run stays readable and reproducible from the
/// export alone even if the custom prompt is later edited or deleted.
struct PromptSnapshot: Codable {
    let id: String
    let title: String
    let isCustom: Bool
    let instructionsHash: String
}

// MARK: - Scoring

/// Scoring for the Prompt Test Lab. Two numbers per cell:
/// - exact match: the final text equals the expected text after trimming and collapsing every whitespace
///   run to one space. This is the strict bar — it catches formatting (list markers, paragraph breaks,
///   sign-off lines) as well as wording.
/// - token F1: word-level F1 over lowercase word multisets (punctuation, list markers and address symbols
///   split words). Order-insensitive on purpose: it measures how much of the expected content survived,
///   while exact match catches order and formatting. A variant can score high F1 with different-but-close
///   wording, which is why the leaderboard ranks by F1 and shows exact match alongside.
enum PromptScoring {
    static func tokens(_ s: String) -> [String] {
        // Same tokenization idea as PolishValidator.words (internal to the FlowCleanup package, so
        // re-implemented here): lowercase words, punctuation splits.
        var out: [String] = []
        var cur = ""
        for c in s.lowercased() {
            if c.isLetter || c.isNumber {
                cur.append(c)
            } else if !cur.isEmpty {
                out.append(cur)
                cur = ""
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func normalized(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func exactMatch(_ output: String, _ expected: String) -> Bool {
        normalized(output) == normalized(expected)
    }

    static func tokenF1(_ output: String, _ expected: String) -> Double {
        let outTokens = tokens(output)
        let expTokens = tokens(expected)
        guard !outTokens.isEmpty, !expTokens.isEmpty else { return 0 }
        var remaining = expTokens
        var hits = 0
        for t in outTokens {
            if let i = remaining.firstIndex(of: t) {
                remaining.remove(at: i)
                hits += 1
            }
        }
        let precision = Double(hits) / Double(outTokens.count)
        let recall = Double(hits) / Double(expTokens.count)
        guard precision + recall > 0 else { return 0 }
        return 2 * precision * recall / (precision + recall)
    }
}

// MARK: - Results

/// One cell of a run: one prompt on one case.
struct PromptCellResult: Codable {
    let caseId: String
    /// LabPrompt id: a built-in rawValue, or "custom:<uuid>".
    let variant: String
    /// The model's accepted output before PostPolish; nil when the model failed, timed out, was rejected,
    /// or any piece fell back to the rules.
    let raw: String?
    /// The final text after PostPolish; nil on failure (the status says why).
    let final: String?
    let status: String
    let exactMatch: Bool
    /// Token F1 vs the case's expected text; 0 when there is no final text.
    let f1: Double
    let seconds: Double
}

/// One full run: every variant over every case, in order. Cancelled runs keep the cells that finished.
struct PromptTestRun: Codable, Identifiable {
    let id: String
    let startedAt: Date
    var finishedAt: Date?
    var cancelled: Bool
    let testSetVersion: Int
    /// LabPrompt ids, in the order they ran.
    let variants: [String]
    /// What each prompt was when the run happened (title + instructions hash); empty for runs
    /// recorded before custom prompts existed, which only ever ran built-ins.
    var promptSnapshots: [PromptSnapshot] = []
    var cells: [PromptCellResult]
}

// MARK: - Store + runner

@MainActor
final class PromptTestLabStore: ObservableObject {
    @Published private(set) var cases: [PromptTestCase] = []
    @Published private(set) var testSetVersion = 0
    @Published private(set) var runs: [PromptTestRun] = [] {
        didSet { persist() }
    }
    @Published private(set) var isRunning = false
    @Published private(set) var currentPrompt = ""
    @Published private(set) var currentCaseIndex = 0
    @Published private(set) var completedCells = 0
    @Published private(set) var totalCells = 0

    /// Which prompts participate in a run, by LabPrompt id. Persisted in UserDefaults; absent means
    /// all built-ins. Custom prompts are included only when checked, so a run never balloons
    /// silently — each extra prompt is +30 AFM calls. Stale ids (a deleted custom) simply match
    /// nothing in selectedPrompts.
    @Published var selectedPromptIds: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(selectedPromptIds), forKey: Prefs.promptLabSelection)
        }
    }

    private var runTask: Task<Void, Never>?

    /// One cell is capped at 15 s, like the keyboard probe. The production polish already times out per
    /// piece, but the lab cap also covers the validator retry and PostPolish, so one stuck cell can never
    /// stall the run.
    static let cellTimeoutSeconds = 15.0

    static var resultsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("prompt-test-lab-results.json")
    }

    init() {
        if let saved = UserDefaults.standard.array(forKey: Prefs.promptLabSelection) as? [String] {
            selectedPromptIds = Set(saved)
        } else {
            selectedPromptIds = Set(ApplePromptVariant.allCases.map(\.rawValue))
        }
        if let url = Bundle.main.url(forResource: "PromptTestCases", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(PromptTestFile.self, from: data) {
            cases = file.cases
            testSetVersion = file.version
        }
        if let data = try? Data(contentsOf: Self.resultsURL),
           let saved = try? Self.decoder.decode([PromptTestRun].self, from: data) {
            runs = saved
        }
    }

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

    var latestRun: PromptTestRun? { runs.last }

    var isAvailable: Bool { LLMPolisher.isAvailable }

    var categoryCounts: [(String, Int)] {
        Dictionary(grouping: cases, by: \.category).mapValues(\.count).sorted { $0.key < $1.key }
    }

    /// Every prompt that can run, built-ins first in enum order, then customs in store order.
    var allLabPrompts: [LabPrompt] {
        ApplePromptVariant.allCases.map(LabPrompt.builtIn)
            + CustomPromptStore.shared.prompts.map(LabPrompt.custom)
    }

    /// The checked prompts, in run order. Stale ids (a deleted custom) match nothing and drop out.
    var selectedPrompts: [LabPrompt] {
        allLabPrompts.filter { selectedPromptIds.contains($0.id) }
    }

    func setSelected(_ prompt: LabPrompt, _ on: Bool) {
        if on { selectedPromptIds.insert(prompt.id) } else { selectedPromptIds.remove(prompt.id) }
    }

    func selectAll() { selectedPromptIds = Set(allLabPrompts.map(\.id)) }
    func selectBuiltInsOnly() { selectedPromptIds = Set(ApplePromptVariant.allCases.map(\.rawValue)) }
    func selectCustomsOnly() {
        selectedPromptIds = Set(CustomPromptStore.shared.prompts.map { "custom:" + $0.id.uuidString })
    }

    /// The cases a prompt runs on: its one targeted case, or every case. A targeted prompt naming a case
    /// that doesn't exist runs zero cells (and drops out of the leaderboard).
    func cases(for prompt: LabPrompt) -> [PromptTestCase] {
        guard let caseId = prompt.targetedCaseId else { return cases }
        return cases.filter { $0.id == caseId }
    }

    /// Cells the next run will execute (targeted prompts count once each, not once per case).
    var plannedCellCount: Int { selectedPrompts.reduce(0) { $0 + cases(for: $1).count } }

    func startRun() {
        let selected = selectedPrompts
        let plan: [(prompt: LabPrompt, cases: [PromptTestCase])] = selected.map { ($0, cases(for: $0)) }
        let total = plan.reduce(0) { $0 + $1.cases.count }
        guard !isRunning, isAvailable, !cases.isEmpty, total > 0 else { return }
        isRunning = true
        completedCells = 0
        totalCells = total
        currentCaseIndex = 0
        currentPrompt = ""
        let version = testSetVersion
        let startedAt = Date()
        runTask = Task {
            var run = PromptTestRun(id: UUID().uuidString, startedAt: startedAt, finishedAt: nil,
                                    cancelled: false, testSetVersion: version,
                                    variants: selected.map(\.id),
                                    promptSnapshots: selected.map {
                                        PromptSnapshot(id: $0.id, title: $0.title, isCustom: $0.isCustom,
                                                       instructionsHash: $0.instructionsHash)
                                    },
                                    cells: [])
            // Sequential, one call at a time: foreground Apple Intelligence is unlimited, but a burst of
            // parallel calls would still contend for the model and muddy the timings.
            for (prompt, promptCases) in plan {
                currentPrompt = prompt.title
                for (index, testCase) in promptCases.enumerated() {
                    if Task.isCancelled { break }
                    currentCaseIndex = index + 1
                    let cell = await runCell(testCase, prompt: prompt)
                    if Task.isCancelled { break }
                    run.cells.append(cell)
                    completedCells += 1
                }
                if Task.isCancelled { break }
            }
            run.cancelled = Task.isCancelled
            run.finishedAt = Date()
            runs.append(run)
            isRunning = false
            runTask = nil
        }
    }

    func cancelRun() {
        runTask?.cancel()
    }

    func clear() {
        runs = []
    }

    // MARK: - Leaderboard

    struct VariantScore: Identifiable {
        var id: String { promptId }
        let promptId: String
        let title: String
        let isCustom: Bool
        let cells: Int
        let failures: Int
        let meanF1: Double
        let exactCount: Int
        var exactPct: Double { cells == 0 ? 0 : Double(exactCount) / Double(cells) * 100 }
    }

    /// Ranked by mean token F1 (primary), exact-match % as the tiebreak. Titles come from the run's
    /// own snapshots; runs recorded before custom prompts existed only ever ran built-ins.
    func leaderboard(for run: PromptTestRun) -> [VariantScore] {
        let prompts: [(id: String, title: String, isCustom: Bool)] = run.promptSnapshots.isEmpty
            ? run.variants.map { id in
                (id: id, title: ApplePromptVariant(rawValue: id)?.title ?? id, isCustom: false)
              }
            : run.promptSnapshots.map { (id: $0.id, title: $0.title, isCustom: $0.isCustom) }
        var scores = prompts.compactMap { prompt -> VariantScore? in
            let cells = run.cells.filter { $0.variant == prompt.id }
            guard !cells.isEmpty else { return nil }
            return VariantScore(promptId: prompt.id, title: prompt.title, isCustom: prompt.isCustom,
                                cells: cells.count,
                                failures: cells.filter { $0.final == nil }.count,
                                meanF1: cells.map(\.f1).reduce(0, +) / Double(cells.count),
                                exactCount: cells.filter(\.exactMatch).count)
        }
        // Targeted prompts each have one cell, so their per-prompt rows are single-case scores. The
        // number that compares against a full-run prompt (e.g. v12 over 96 cases) is the aggregate
        // across all targeted cells — add it as its own leaderboard row.
        let targetedIds = Set(prompts.filter { $0.title.hasPrefix("targeted:") }.map(\.id))
        if targetedIds.count > 1 {
            let cells = run.cells.filter { targetedIds.contains($0.variant) }
            if !cells.isEmpty {
                scores.append(VariantScore(promptId: "targeted:combined",
                                           title: "targeted:* combined (\(targetedIds.count) prompts)",
                                           isCustom: true,
                                           cells: cells.count,
                                           failures: cells.filter { $0.final == nil }.count,
                                           meanF1: cells.map(\.f1).reduce(0, +) / Double(cells.count),
                                           exactCount: cells.filter(\.exactMatch).count))
            }
        }
        return scores.sorted { ($0.meanF1, $0.exactPct) > ($1.meanF1, $1.exactPct) }
    }

    /// Display title for a cell's prompt id: the run's snapshot first (what it was when it ran),
    /// then the live prompt list (it may have been renamed since), then the built-in title.
    func title(for promptId: String, in run: PromptTestRun?) -> String {
        if let run, let snap = run.promptSnapshots.first(where: { $0.id == promptId }) { return snap.title }
        if let live = allLabPrompts.first(where: { $0.id == promptId }) { return live.title }
        return ApplePromptVariant(rawValue: promptId)?.title ?? promptId
    }

    func cells(for run: PromptTestRun, caseId: String) -> [PromptCellResult] {
        run.cells.filter { $0.caseId == caseId }
    }

    // MARK: - One cell

    private enum CellOutcome {
        case done(Polished)
        case labTimeout
    }

    /// The production AFM path for one case under one prompt: LLMPolisher.polish with the prompt's
    /// instructions (chunking, validator, retry) then PostPolish — exactly the steps
    /// AppleFoundationModelEngine.clean performs for a real dictation. Style is the current writing
    /// style and the vocabulary is empty, so runs are comparable across devices.
    private struct Polished {
        let raw: String?
        let final: String?
        let status: String
    }

    private func polishCell(_ testCase: PromptTestCase, prompt: LabPrompt) async -> Polished {
        let result = await LLMPolisher.polish(raw: testCase.raw, spokenCommands: true,
                                              style: StyleStore.current, vocabulary: [],
                                              instructions: prompt.instructions)
        guard let text = result.text else {
            return Polished(raw: result.raw, final: nil, status: result.status)
        }
        let final = PostPolish.finish(text, paragraphs: true, fixQuestions: !TextPipeline.rawHasQuestion(testCase.raw))
        return Polished(raw: result.raw, final: final, status: result.status)
    }

    private func runCell(_ testCase: PromptTestCase, prompt: LabPrompt) async -> PromptCellResult {
        let start = Date()
        let outcome = await withTaskGroup(of: CellOutcome.self) { group in
            group.addTask { await .done(self.polishCell(testCase, prompt: prompt)) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(Self.cellTimeoutSeconds * 1_000_000_000))
                return .labTimeout
            }
            let first = await group.next() ?? .labTimeout
            group.cancelAll()
            return first
        }
        let seconds = Date().timeIntervalSince(start)
        switch outcome {
        case .labTimeout:
            return PromptCellResult(caseId: testCase.id, variant: prompt.id, raw: nil, final: nil,
                                    status: "timed out (15 s lab cap)", exactMatch: false, f1: 0, seconds: seconds)
        case .done(let polished):
            guard let final = polished.final else {
                return PromptCellResult(caseId: testCase.id, variant: prompt.id, raw: polished.raw,
                                        final: nil, status: polished.status, exactMatch: false, f1: 0, seconds: seconds)
            }
            return PromptCellResult(caseId: testCase.id, variant: prompt.id, raw: polished.raw, final: final,
                                    status: polished.status,
                                    exactMatch: PromptScoring.exactMatch(final, testCase.expected),
                                    f1: PromptScoring.tokenF1(final, testCase.expected), seconds: seconds)
        }
    }

    // MARK: - Persistence + export

    var exportData: Data {
        (try? Self.encoder.encode(runs)) ?? Data()
    }

    /// Shareable files for the run history: the full JSON plus a readable summary of the latest run.
    func exportFiles() -> [URL] {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dir = FileManager.default.temporaryDirectory
        let json = dir.appendingPathComponent("FlowDictate-PromptLab-\(stamp).json")
        let md = dir.appendingPathComponent("FlowDictate-PromptLab-\(stamp).md")
        try? exportData.write(to: json)
        try? summary.data(using: .utf8)?.write(to: md)
        return [json, md]
    }

    var summary: String {
        var lines = ["# Flow Dictate Prompt Test Lab", ""]
        lines.append("Test set v\(testSetVersion) · \(cases.count) cases · \(allLabPrompts.count) prompts available")
        lines.append("App \(BuildInfo.app["version"] ?? "") (\(BuildInfo.app["build"] ?? "")), commit \(BuildInfo.app["commit"] ?? "")")
        guard let run = latestRun else {
            lines.append("No runs yet.")
            return lines.joined(separator: "\n")
        }
        let stamp = ISO8601DateFormatter().string(from: run.startedAt)
        lines.append("Run \(stamp) · \(run.cancelled ? "cancelled" : "complete") · \(run.cells.count) cells")
        let promptLine = run.promptSnapshots.isEmpty
            ? run.variants.map { ApplePromptVariant(rawValue: $0)?.title ?? $0 }.joined(separator: " · ")
            : run.promptSnapshots.map { snap in
                snap.isCustom ? "\(snap.title) (custom, sha \(snap.instructionsHash))" : snap.title
              }.joined(separator: " · ")
        lines.append("Prompts: " + promptLine)
        lines.append("")
        lines.append("## Leaderboard (mean token F1)")
        for (i, s) in leaderboard(for: run).enumerated() {
            lines.append("\(i + 1). \(s.title)\(s.isCustom ? " (custom)" : ""): F1 \(String(format: "%.1f", s.meanF1 * 100))% · exact \(s.exactCount)/\(s.cells) · failures \(s.failures)")
        }
        for testCase in cases {
            lines.append("")
            lines.append("## \(testCase.id) (\(testCase.category))")
            lines.append("Raw: \(testCase.raw)")
            lines.append("Expected:\n\(testCase.expected)")
            for cell in cells(for: run, caseId: testCase.id) {
                let title = title(for: cell.variant, in: run)
                lines.append("\(title): \(cell.final ?? "(no output: \(cell.status))") [F1 \(String(format: "%.2f", cell.f1))\(cell.exactMatch ? ", exact" : "")]")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func persist() {
        try? exportData.write(to: Self.resultsURL, options: .atomic)
    }
}
