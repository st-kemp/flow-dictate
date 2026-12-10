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

/// One cell of a run: one variant on one case.
struct PromptCellResult: Codable {
    let caseId: String
    /// ApplePromptVariant.rawValue.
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
    /// ApplePromptVariant.rawValues, in the order they ran.
    let variants: [String]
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
    @Published private(set) var currentVariant = ""
    @Published private(set) var currentCaseIndex = 0
    @Published private(set) var completedCells = 0
    @Published private(set) var totalCells = 0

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

    func startRun() {
        guard !isRunning, isAvailable, !cases.isEmpty else { return }
        isRunning = true
        completedCells = 0
        totalCells = cases.count * ApplePromptVariant.allCases.count
        currentCaseIndex = 0
        currentVariant = ""
        let variants = ApplePromptVariant.allCases
        let testCases = cases
        let version = testSetVersion
        let startedAt = Date()
        runTask = Task {
            var run = PromptTestRun(id: UUID().uuidString, startedAt: startedAt, finishedAt: nil,
                                    cancelled: false, testSetVersion: version,
                                    variants: variants.map(\.rawValue), cells: [])
            // Sequential, one call at a time: foreground Apple Intelligence is unlimited, but a burst of
            // parallel calls would still contend for the model and muddy the timings.
            for variant in variants {
                currentVariant = variant.title
                for (index, testCase) in testCases.enumerated() {
                    if Task.isCancelled { break }
                    currentCaseIndex = index + 1
                    let cell = await runCell(testCase, variant: variant)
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
        var id: String { variant.rawValue }
        let variant: ApplePromptVariant
        let cells: Int
        let failures: Int
        let meanF1: Double
        let exactCount: Int
        var exactPct: Double { cells == 0 ? 0 : Double(exactCount) / Double(cells) * 100 }
    }

    /// Ranked by mean token F1 (primary), exact-match % as the tiebreak.
    func leaderboard(for run: PromptTestRun) -> [VariantScore] {
        run.variants.compactMap { raw in
            guard let variant = ApplePromptVariant(rawValue: raw) else { return nil }
            let cells = run.cells.filter { $0.variant == raw }
            guard !cells.isEmpty else { return nil }
            return VariantScore(variant: variant, cells: cells.count,
                                failures: cells.filter { $0.final == nil }.count,
                                meanF1: cells.map(\.f1).reduce(0, +) / Double(cells.count),
                                exactCount: cells.filter(\.exactMatch).count)
        }.sorted { ($0.meanF1, $0.exactPct) > ($1.meanF1, $1.exactPct) }
    }

    func cells(for run: PromptTestRun, caseId: String) -> [PromptCellResult] {
        run.cells.filter { $0.caseId == caseId }
    }

    // MARK: - One cell

    private enum CellOutcome {
        case done(Polished)
        case labTimeout
    }

    /// The production AFM path for one case under one variant: LLMPolisher.polish (chunking, validator,
    /// retry) then PostPolish — exactly the steps AppleFoundationModelEngine.clean performs for a real
    /// dictation, with only the variant overridden. Style is the current writing style and the vocabulary
    /// is empty, so runs are comparable across devices.
    private struct Polished {
        let raw: String?
        let final: String?
        let status: String
    }

    private func polishCell(_ testCase: PromptTestCase, variant: ApplePromptVariant) async -> Polished {
        let result = await LLMPolisher.polish(raw: testCase.raw, spokenCommands: true,
                                              style: StyleStore.current, vocabulary: [], variant: variant)
        guard let text = result.text else {
            return Polished(raw: result.raw, final: nil, status: result.status)
        }
        let final = PostPolish.finish(text, paragraphs: true, fixQuestions: !TextPipeline.rawHasQuestion(testCase.raw))
        return Polished(raw: result.raw, final: final, status: result.status)
    }

    private func runCell(_ testCase: PromptTestCase, variant: ApplePromptVariant) async -> PromptCellResult {
        let start = Date()
        let outcome = await withTaskGroup(of: CellOutcome.self) { group in
            group.addTask { await .done(self.polishCell(testCase, variant: variant)) }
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
            return PromptCellResult(caseId: testCase.id, variant: variant.rawValue, raw: nil, final: nil,
                                    status: "timed out (15 s lab cap)", exactMatch: false, f1: 0, seconds: seconds)
        case .done(let polished):
            guard let final = polished.final else {
                return PromptCellResult(caseId: testCase.id, variant: variant.rawValue, raw: polished.raw,
                                        final: nil, status: polished.status, exactMatch: false, f1: 0, seconds: seconds)
            }
            return PromptCellResult(caseId: testCase.id, variant: variant.rawValue, raw: polished.raw, final: final,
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
        lines.append("Test set v\(testSetVersion) · \(cases.count) cases · \(ApplePromptVariant.allCases.count) variants")
        lines.append("App \(BuildInfo.app["version"] ?? "") (\(BuildInfo.app["build"] ?? "")), commit \(BuildInfo.app["commit"] ?? "")")
        guard let run = latestRun else {
            lines.append("No runs yet.")
            return lines.joined(separator: "\n")
        }
        let stamp = ISO8601DateFormatter().string(from: run.startedAt)
        lines.append("Run \(stamp) · \(run.cancelled ? "cancelled" : "complete") · \(run.cells.count) cells")
        lines.append("")
        lines.append("## Leaderboard (mean token F1)")
        for (i, s) in leaderboard(for: run).enumerated() {
            lines.append("\(i + 1). \(s.variant.title): F1 \(String(format: "%.1f", s.meanF1 * 100))% · exact \(s.exactCount)/\(s.cells) · failures \(s.failures)")
        }
        for testCase in cases {
            lines.append("")
            lines.append("## \(testCase.id) (\(testCase.category))")
            lines.append("Raw: \(testCase.raw)")
            lines.append("Expected:\n\(testCase.expected)")
            for cell in cells(for: run, caseId: testCase.id) {
                let title = ApplePromptVariant(rawValue: cell.variant)?.title ?? cell.variant
                lines.append("\(title): \(cell.final ?? "(no output: \(cell.status))") [F1 \(String(format: "%.2f", cell.f1))\(cell.exactMatch ? ", exact" : "")]")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func persist() {
        try? exportData.write(to: Self.resultsURL, options: .atomic)
    }
}
