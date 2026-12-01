import Foundation

struct TranslationHistoryEntry: Codable, Equatable, Identifiable {
    fileprivate(set) var id: UUID
    let date: Date
    let sourceText: String
    let translatedText: String
    let sourceLanguage: String
    let targetLanguage: String

    init(sourceText: String, translatedText: String, sourceLanguage: String, targetLanguage: String, date: Date = Date()) {
        self.id = UUID()
        self.date = date
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || sourceText.localizedStandardContains(query) || translatedText.localizedStandardContains(query)
    }

    fileprivate func hasSameTranslation(as other: Self) -> Bool {
        sourceLanguage == other.sourceLanguage && targetLanguage == other.targetLanguage
            && sourceText == other.sourceText && translatedText == other.translatedText
    }
}

struct TranslationHistoryStore {
    static let retentionLimit = 200

    private let file: URL

    init(directory: URL) {
        file = directory.appendingPathComponent("translation-history.json", isDirectory: false)
    }

    func load() throws -> [TranslationHistoryEntry] {
        try load(from: file)
    }

    func record(_ entry: TranslationHistoryEntry) throws -> [TranslationHistoryEntry] {
        try update { entries in
            var latest = entry
            if let previous = entries.first(where: { $0.hasSameTranslation(as: entry) }) {
                latest.id = previous.id
            }
            entries.removeAll { $0.hasSameTranslation(as: entry) }
            entries.insert(latest, at: 0)
            if entries.count > Self.retentionLimit {
                entries.removeLast(entries.count - Self.retentionLimit)
            }
        }
    }

    func remove(id: UUID) throws -> [TranslationHistoryEntry] {
        try update { entries in
            entries.removeAll { $0.id == id }
        }
    }

    private func load(from url: URL) throws -> [TranslationHistoryEntry] {
        do {
            return try JSONDecoder().decode([TranslationHistoryEntry].self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    private func update(_ change: (inout [TranslationHistoryEntry]) -> Void) throws -> [TranslationHistoryEntry] {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<[TranslationHistoryEntry], Error>?
        // Serialize each read/modify/write with other app instances and preserve the previous file if writing fails.
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
            result = Result {
                var entries = try load(from: url)
                change(&entries)
                try JSONEncoder().encode(entries).write(to: url, options: .atomic)
                return entries
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
