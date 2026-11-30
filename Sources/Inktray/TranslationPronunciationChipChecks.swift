import Foundation

enum TranslationPronunciationChipChecks {
    static func run() throws -> [String: Any] {
        let both = TranslationPronunciationParser.readings(from: WordPronunciation(label: "音标", value: "英 /həˈləʊ/ · 美 /həˈloʊ/", language: "en"))
        try require(both.map(\.accent) == [.british, .american] && both.map(\.value) == ["/həˈləʊ/", "/həˈloʊ/"],
                    "Explicit dictionary dialects were not separated without changing their values")
        let american = TranslationPronunciationParser.readings(from: WordPronunciation(label: "美音", value: "/ɹʌn/", language: "en"))
        try require(american.count == 1 && american.first?.accent == .american && american.first?.value == "/ɹʌn/",
                    "An American-only fallback gained another dialect")
        let neutral = TranslationPronunciationParser.readings(from: WordPronunciation(label: "音标", value: "/ˈapəl/", language: "en"))
        try require(neutral.count == 1 && neutral.first?.accent == nil && neutral.first?.value == "/ˈapəl/",
                    "An unlabelled dictionary pronunciation gained a dialect")
        let chinese = TranslationPronunciationParser.readings(from: WordPronunciation(label: "拼音", value: "yínháng", language: "zh-Hans"))
        try require(chinese.count == 1 && chinese.first?.label == "拼音" && chinese.first?.value == "yínháng" && chinese.first?.accent == nil,
                    "Pinyin was changed or acquired an English dialect")
        let malformed = TranslationPronunciationParser.readings(from: WordPronunciation(label: "音标", value: "英 /one/ · 英 /two/", language: "en"))
        try require(malformed.count == 1 && malformed.first?.accent == nil, "Duplicate labels were treated as separate dialects")
        let empty = TranslationPronunciationParser.readings(from: WordPronunciation(label: "音标", value: "  ", language: "en"))
        try require(empty.isEmpty, "An empty reading produced a playable chip")
        return ["explicitBritishAndAmerican": "passed", "americanFallbackStaysAmerican": "passed", "unlabelledIPAUsesCurrentPreference": "passed",
                "pinyinPreserved": "passed", "malformedDialectLabelsNotGuessed": "passed", "emptyReadingsHidden": "passed"]
    }
    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "self-check.pronunciation-chip", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
