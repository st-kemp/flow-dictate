import CryptoKit
import Foundation

// MARK: - Custom prompts: loadable Apple Intelligence prompts, no app update needed
//
// Stephen writes prompts himself (and I send him prompt files); they are imported in the Prompt Test
// Lab, run against the built-ins, edited in-app, and — once a winner emerges — can become the active
// cleanup prompt in Settings > Cleanup. A custom prompt is just a name plus the full instructions text
// that plays the same role as a built-in variant's `instructions`: it is handed to the model as the
// LanguageModelSession instructions, through the exact same chunking / validator / retry path
// (LLMPolisher.polish(instructions:)), so lab results compare prompts, not code paths.
//
// Storage: Documents/custom-prompts.json (this app's sandbox, visible in Files like the lab results).
// The store is the UI source of truth; PromptChoice resolves the active prompt by reading the same
// file straight from disk, so production code (LLMPolisher, DictationController) never needs the
// @MainActor store.

/// One custom prompt. `id` never changes (editing keeps it), so past lab runs still reference it
/// by id+name and the active-prompt selection in Settings keeps working after an edit.
struct CustomPrompt: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var instructions: String
    var createdAt: Date
    var modifiedAt: Date
}

/// The import schema: one prompt is {name, instructions}. A JSON file may hold an array of these
/// or a single object. Example file:
///
///     [
///       { "name": "Short lists only",
///         "instructions": "You are a transcription cleanup assistant. ... (full prompt text)" }
///     ]
///
/// A plain .txt/.md file is one prompt: the name comes from the filename (extension stripped) and
/// the instructions are the whole file contents. The export uses the same JSON array schema, so an
/// exported file can be imported again as-is.
struct CustomPromptImport: Codable {
    let name: String
    let instructions: String
}

struct CustomPromptImportResult {
    let importedNames: [String]
    let skipped: Int
    let error: String?

    var message: String {
        if let error { return error }
        if importedNames.isEmpty {
            return skipped > 0
                ? "Nothing imported — \(skipped) entr\(skipped == 1 ? "y was" : "ies were") empty."
                : "Nothing imported — no usable prompts in that file."
        }
        var text = "Imported \(importedNames.count) prompt\(importedNames.count == 1 ? "" : "s"): "
            + importedNames.joined(separator: ", ")
        if skipped > 0 { text += " · skipped \(skipped) empty entr\(skipped == 1 ? "y" : "ies")" }
        return text
    }
}

@MainActor
final class CustomPromptStore: ObservableObject {
    static let shared = CustomPromptStore()

    nonisolated static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("custom-prompts.json")
    }

    @Published private(set) var prompts: [CustomPrompt] = [] {
        didSet { persist() }
    }

    init() {
        prompts = Self.loadFromDisk()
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

    /// Synchronous disk read, for non-isolated callers (PromptChoice). Same file the store persists.
    /// Uses a local decoder (not the shared one) so it is safe to call from any thread.
    nonisolated static func loadFromDisk() -> [CustomPrompt] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CustomPrompt].self, from: data)) ?? []
    }

    nonisolated static func promptFromDisk(id: UUID) -> CustomPrompt? {
        loadFromDisk().first { $0.id == id }
    }

    /// First 16 hex chars of the SHA-256 of the instructions; recorded in lab results so a run is
    /// reproducible from the prompt export alone, even if the prompt is later edited or deleted.
    nonisolated static func instructionsHash(_ instructions: String) -> String {
        let digest = SHA256.hash(data: Data(instructions.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    func add(name: String, instructions: String) -> CustomPrompt {
        let prompt = CustomPrompt(id: UUID(), name: name, instructions: instructions,
                                  createdAt: Date(), modifiedAt: Date())
        prompts.append(prompt)
        return prompt
    }

    func update(_ prompt: CustomPrompt, name: String, instructions: String) {
        guard let index = prompts.firstIndex(where: { $0.id == prompt.id }) else { return }
        prompts[index].name = name
        prompts[index].instructions = instructions
        prompts[index].modifiedAt = Date()
    }

    func delete(_ prompt: CustomPrompt) {
        prompts.removeAll { $0.id == prompt.id }
        // If the deleted prompt was the active cleanup prompt, fall back to Detailed v2 so the
        // stored selection never points at a prompt that no longer exists.
        if Prefs.string(Prefs.applePromptVariant, default: "") == "custom:" + prompt.id.uuidString {
            UserDefaults.standard.set(ApplePromptVariant.detailedV2.rawValue, forKey: Prefs.applePromptVariant)
        }
    }

    // MARK: - Import / export

    /// Imports prompts from a file picked in Files: JSON ({name, instructions} array or single
    /// object) or plain text (.txt/.md, one prompt per file). Empty entries are skipped and counted,
    /// never fatal to the rest of the import.
    func importFile(_ url: URL) -> CustomPromptImportResult {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            return CustomPromptImportResult(importedNames: [], skipped: 0,
                                           error: "Couldn't read that file as text.")
        }
        var imported: [CustomPrompt] = []
        var skipped = 0
        if url.pathExtension.lowercased() == "json" {
            let data = Data(text.utf8)
            if let list = try? Self.decoder.decode([CustomPromptImport].self, from: data) {
                for item in list { addImport(item, to: &imported, skipped: &skipped) }
            } else if let single = try? Self.decoder.decode(CustomPromptImport.self, from: data) {
                addImport(single, to: &imported, skipped: &skipped)
            } else {
                return CustomPromptImportResult(importedNames: [], skipped: 0,
                    error: "Not valid prompt JSON — expected an array of {name, instructions} objects (or a single object).")
            }
        } else {
            let name = url.deletingPathExtension().lastPathComponent
            addImport(CustomPromptImport(name: name, instructions: text), to: &imported, skipped: &skipped)
        }
        if !imported.isEmpty { prompts.append(contentsOf: imported) }
        return CustomPromptImportResult(importedNames: imported.map(\.name), skipped: skipped, error: nil)
    }

    private func addImport(_ item: CustomPromptImport, to imported: inout [CustomPrompt], skipped: inout Int) {
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = item.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !instructions.isEmpty else {
            skipped += 1
            return
        }
        imported.append(CustomPrompt(id: UUID(), name: name, instructions: instructions,
                                     createdAt: Date(), modifiedAt: Date()))
    }

    /// The export is the same {name, instructions} JSON array the import accepts.
    var exportData: Data {
        let items = prompts.map { CustomPromptImport(name: $0.name, instructions: $0.instructions) }
        return (try? Self.encoder.encode(items)) ?? Data()
    }

    /// Temp file for sharing via ShareLink.
    func exportFile() -> URL? {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlowDictate-CustomPrompts-\(stamp).json")
        do {
            try exportData.write(to: url)
            return url
        } catch { return nil }
    }

    private func persist() {
        guard let data = try? Self.encoder.encode(prompts) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

// MARK: - Active prompt selection

/// Which Apple Intelligence prompt is active for real dictation: a built-in variant, or a custom
/// prompt loaded in the Test Lab. The stored value in Prefs.applePromptVariant is a built-in
/// rawValue, or "custom:<uuid>" — built-in values from older builds keep working unchanged, and a
/// custom id that no longer exists (deleted) falls back to Detailed v2.
enum PromptChoice: Equatable {
    case builtIn(ApplePromptVariant)
    case custom(UUID)

    static var current: PromptChoice {
        let raw = Prefs.string(Prefs.applePromptVariant, default: ApplePromptVariant.detailedV2.rawValue)
        if raw.hasPrefix("custom:"),
           let id = UUID(uuidString: String(raw.dropFirst("custom:".count))) {
            return .custom(id)
        }
        return .builtIn(ApplePromptVariant(rawValue: raw) ?? .detailedV2)
    }

    var storageValue: String {
        switch self {
        case .builtIn(let variant): return variant.rawValue
        case .custom(let id): return "custom:" + id.uuidString
        }
    }

    var title: String {
        switch self {
        case .builtIn(let variant): return variant.title
        case .custom(let id):
            return (CustomPromptStore.promptFromDisk(id: id)?.name ?? "Custom prompt") + " (custom)"
        }
    }

    var instructions: String {
        switch self {
        case .builtIn(let variant): return variant.instructions
        case .custom(let id):
            return CustomPromptStore.promptFromDisk(id: id)?.instructions
                ?? ApplePromptVariant.detailedV2.instructions
        }
    }
}
