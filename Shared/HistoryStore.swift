import Foundation

struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: String
    let date: Date
    let text: String
    let raw: String
    let style: String
    let usedAI: Bool
}

/// Every dictation, newest first, as JSON in the App Group container (so the keyboard could read it too), or in
/// the app's Documents folder when the App Group isn't available.
enum HistoryStore {
    static let maxEntries = 1000

    static var fileURL: URL {
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupID) {
            return group.appendingPathComponent("history.json")
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("history.json")
    }

    static func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }

    static func save(_ entries: [HistoryEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(Array(entries.prefix(maxEntries))) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func append(_ entry: HistoryEntry) {
        var all = load()
        all.insert(entry, at: 0)
        save(all)
    }

    static func clear() { save([]) }
}
