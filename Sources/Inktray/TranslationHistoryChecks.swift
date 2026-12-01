import Foundation

enum TranslationHistoryChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let fixtureDirectory = directory.appendingPathComponent("history-\(UUID())", isDirectory: true)
        let file = fixtureDirectory.appendingPathComponent("translation-history.json")
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let store = TranslationHistoryStore(directory: fixtureDirectory)
        try require(store.load().isEmpty, "Missing history did not start empty")

        let first = fixture("BeforeCreateOrder", sourceLanguage: "en")
        let differentLanguage = fixture("BeforeCreateOrder", sourceLanguage: "auto")
        try require(store.record(first) == [first], "First translation was not saved")
        try require(TranslationHistoryStore(directory: fixtureDirectory).load() == [first], "Reopening lost a translation")
        try require(first.matches(" createorder ") && first.matches("订单") && !first.matches("unrelated"),
                    "Search did not match source and translation text")

        _ = try store.record(differentLanguage)
        let repeated = fixture("BeforeCreateOrder", sourceLanguage: "en")
        let afterRepeat = try store.record(repeated)
        try require(afterRepeat.map(\.id) == [first.id, differentLanguage.id] && afterRepeat.first?.date == repeated.date,
                    "Repeat did not move the matching translation to the top with its original ID")
        try require(store.remove(id: first.id) == [differentLanguage], "Deleting a translation also affected another entry")
        try require(TranslationHistoryStore(directory: fixtureDirectory).load() == [differentLanguage], "Deletion did not persist")

        let oldEntries = (0..<TranslationHistoryStore.retentionLimit).map { fixture("translation \($0)") }
        try JSONEncoder().encode(oldEntries).write(to: file, options: .atomic)
        let latest = fixture("latest")
        let retained = try store.record(latest)
        try require(retained == [latest] + oldEntries.dropLast(), "History did not discard the oldest entry when full")

        let damaged = Data("{incomplete".utf8)
        try damaged.write(to: file, options: .atomic)
        do {
            _ = try store.record(latest)
            throw failure("A damaged history file was accepted")
        } catch is DecodingError {
            try require(Data(contentsOf: file) == damaged, "A damaged history file was overwritten")
        }

        return ["roundTrip": "passed", "sourceAndResultSearch": "passed", "dedupeAndRecency": "passed",
                "deleteAndReopen": "passed", "retention": "passed", "preserveDamagedFile": "passed"]
    }

    private static func fixture(_ text: String, sourceLanguage: String = "en") -> TranslationHistoryEntry {
        TranslationHistoryEntry(sourceText: text, translatedText: "创建订单之前", sourceLanguage: sourceLanguage, targetLanguage: "zh-Hans")
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.translation-history", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
