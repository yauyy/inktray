import Foundation
import CryptoKit

/// Offline fixtures exercise word boundaries, dictionary collisions, fallback
/// reads and cancellation. No model request, user text or speech is involved.
@MainActor enum WordPronunciationChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        for text in ["hello", " Hello! ", "can't", "‘world’", "ice-cream", "résumé", "银行", "中文"] {
            try require(WordPronunciationProvider.isSingleWord(text), "Single word was rejected: \(text)")
        }
        for text in ["", "hello world", "hello\nworld", "https://example.com", "word.name", "user@example.com", "some_var", "1234", "中English", "这是一句话", "你好世界", "😀"] {
            try require(!WordPronunciationProvider.isSingleWord(text), "Prose or code was treated as one word: \(text)")
        }
        try require(WordPronunciationProvider.normalizedTerm(" “Hello!” ") == "Hello", "Surrounding punctuation was not normalized")
        try require(WordPronunciationProvider.normalizedTerm("can’t") == "can't", "Typographic apostrophe was not normalized")

        let hello = "hello | BrE həˈləʊ, AmE həˈloʊ | noun greeting"
        try require(WordPronunciationProvider.englishIPA(term: "hello", definition: hello)?.value == "英 /həˈləʊ/ · 美 /həˈloʊ/", "Oxford English dialect readings were not preserved")
        try require(WordPronunciationProvider.englishIPA(term: "record", definition: "record A. noun | BrE ˈrɛkɔːd, AmE ˈrɛkərd | definition") != nil, "POS before IPA was rejected")
        try require(WordPronunciationProvider.englishIPA(term: "bank", definition: "bank 1 | BrE baŋk, AmE bæŋk | definition") != nil, "Homograph number before IPA was rejected")
        try require(WordPronunciationProvider.englishIPA(term: "apple", definition: "apple | ˈapəl | noun fruit")?.label == "音标", "Unlabelled IPA field was not read")
        for (term, definition) in [
            ("run", "瞤 rún （瞤）动 眼皮跳动。"),
            ("cat", "catfish | BrE ˈkatfɪʃ, AmE ˈkætˌfɪʃ | fish"),
            ("good", "good morning | BrE ɡʊd ˈmɔːnɪŋ, AmE ɡʊd ˈmɔrnɪŋ | greeting"),
            ("ice", "ice cream | BrE ˈʌɪs kriːm, AmE ˈaɪs krim | dessert"),
            ("word", "word | an ordinary definition | noun"),
            ("word", "word | BrE 汉字, AmE 汉字 | invalid")
        ] {
            try require(WordPronunciationProvider.englishIPA(term: term, definition: definition) == nil, "Unrelated dictionary entry became IPA for \(term)")
        }
        try require(WordPronunciationProvider.chinesePinyin(term: "银行", definition: "银行 yínháng 名 金融机构。") == "yínháng", "Chinese headword pinyin was not read")
        try require(WordPronunciationProvider.chinesePinyin(term: "銀行", definition: "銀ㄧㄣˊ行ㄏㄤˊ ㄧㄣˊ ㄏㄤˊ | yín háng | a bank") == "yín háng", "Traditional dictionary pinyin was not read")
        try require(WordPronunciationProvider.chinesePinyin(term: "重庆", definition: "重庆 Chónɡqìnɡ noun Chongqing") == "Chóngqìng", "Definition text leaked into the pinyin")
        try require(WordPronunciationProvider.chinesePinyin(term: "的", definition: "的 de 助 用在词或词组后。") == "de", "Neutral-tone pinyin was rejected")
        try require(WordPronunciationProvider.chinesePinyin(term: "银行", definition: "银行 work 名 金融机构。") == nil, "English definition became pinyin")
        try require(WordPronunciationProvider.chinesePinyin(term: "银行", definition: "银行家 yínhángjiā 名 职业。") == nil, "A longer headword became pinyin")

        let dictionaryText = """
        zzz Z IY1
        run R AH1 N
        hello HH AH0 L OW1
        record R AH0 K AO1 R D
        record(2) R EH1 K ER0 D
        hello(2) HH EH0 L OW1 # alternate
        like L AY1 K
        """
        let fixture = CMUPronunciationDictionary(contents: dictionaryText)
        try require(fixture.pronunciations(for: "hello").count == 2 && fixture.pronunciations(for: "run") == [["R", "AH1", "N"]], "Unsorted dictionary entries or pronunciation variants were lost")
        try require(fixture.pronunciations(for: "rec") == [] && fixture.pronunciations(for: "missing") == [], "Dictionary lookup accepted a headword prefix")
        try require(CMUPhonemes.ipa(["R", "AH1", "N"]) == "ɹʌn", "Monosyllable ARPAbet conversion is wrong")
        try require(CMUPhonemes.ipa(["HH", "AH0", "L", "OW1"]) == "həˈloʊ", "Stress was placed on the vowel instead of its syllable")
        try require(CMUPhonemes.ipa(["R", "EH1", "K", "ER0", "D"]) == "ˈɹɛkɚd", "Unstressed rhotic vowel conversion is wrong")
        try require(CMUPhonemes.ipa(["B", "Y", "UW1", "T", "AH0", "F", "AH0", "L"]) == "ˈbjutəfəl", "Initial onset stress or schwa conversion is wrong")
        try require(CMUPhonemes.ipa(["BOGUS"]) == nil && CMUPhonemes.ipa(["R"]) == nil && CMUPhonemes.ipa(["R1", "AH0"]) == nil, "Unknown phonemes were guessed")

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixtureURL = directory.appendingPathComponent("pronunciation-fixture.dict")
        try dictionaryText.write(to: fixtureURL, atomically: true, encoding: .utf8)
        let calls = PronunciationLookupCounter()
        let definitions = ["hello": hello, "record": "record | BrE ˈrɛkɔːd, AmE ˈrɛkərd | noun", "run": "瞤 rún 动 眼皮跳动。", "银行": "银行 yínháng 名 金融机构。", "重庆": "重庆 Chónɡqìnɡ noun Chongqing"]
        let provider = WordPronunciationProvider(definitionLookup: { term in calls.record(term); return definitions[term] }, cmuURL: fixtureURL, cacheCapacity: 3)
        let first = await provider.lookup(text: " hello! ", language: "en")
        let repeated = await provider.lookup(text: "hello", language: "en")
        try require(first != nil && first == repeated && calls.count("hello") == 1, "Repeated word lookup did not use the cache")
        _ = await provider.lookup(text: "unknownword", language: "en")
        _ = await provider.lookup(text: "unknownword", language: "en")
        try require(calls.count("unknownword") == 1, "Missing word was not cached")
        let fallback = await provider.lookup(text: "run", language: "en")
        try require(fallback?.label == "美音" && fallback?.value == "/ɹʌn/" && fallback?.guide?.english == "ruhn", "Wrong-script system match did not fall back to CMUdict")
        try require(first?.value == "英 /həˈləʊ/ · 美 /həˈloʊ/" && first?.guide?.english == "huh·LOH" &&
                    first?.guide?.chinese == "哈·喽", "Beginner guide lost the system IPA or CMU stress")
        let chinese = await provider.lookup(text: "銀行", language: "zh-Hant")
        try require(chinese?.value == "yínháng", "Traditional-to-simplified lookup fallback failed")
        let place = await provider.lookup(text: "重慶", language: "zh-Hant")
        try require(place?.value == "Chóngqìng", "Traditional place name did not use dictionary pinyin")
        _ = await provider.lookup(text: "hello", language: "en")
        try require(calls.count("hello") == 2, "Bounded cache did not evict its oldest word")
        try require(await provider.lookup(text: "hello", language: "fr") == nil, "Explicit French acquired an English reading")
        let record = await provider.lookup(text: "record", language: "en")
        try require(record?.guide?.english == "REHK·erd", "Guide did not match the dictionary variant")
        let beforePhrase = calls.total
        try require(await provider.lookup(text: "hello world", language: "en") == nil && calls.total == beforePhrase, "Phrase still queried the dictionary")
        let canceled = Task { await provider.lookup(text: "cancelledword", language: "en") }
        canceled.cancel()
        try require(await canceled.value == nil && calls.count("cancelledword") == 0, "A canceled lookup still read or returned a pronunciation")

        guard let bundledURL = WordPronunciationProvider.bundledCMUURL,
              let bundled = CMUPronunciationDictionary(url: bundledURL) else { throw failure("Bundled CMUdict was not copied into the app") }
        let digest = SHA256.hash(data: try Data(contentsOf: bundledURL)).map { String(format: "%02x", $0) }.joined()
        try require(digest == "81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22", "Bundled dictionary differs from its pinned upstream source")
        for word in ["run", "like", "name", "hello", "sepultura", "sepulveda", "stilted", "stilton", "'bout", "zywicki"] {
            try require(!bundled.pronunciations(for: word).compactMap(CMUPhonemes.ipa).isEmpty, "Bundled dictionary lookup failed for \(word)")
        }
        let offline = WordPronunciationProvider(definitionLookup: { _ in nil })
        let translation = await offline.lookup(text: "Translation", language: "auto")
        try require(translation?.guide?.english == "tranz·LAY·shuhn" && translation?.guide?.chinese == "船兹·雷·申" &&
                    translation?.guide?.syllables.map(\.stressed) == [false, true, false] &&
                    translation?.guide?.syllables.first?.trailing == "兹", "Translation lost its stress or short final consonant")
        for (word, expected) in [
            ("translate", "船兹·雷特"), ("drive", "拽夫"), ("quick", "奎克"), ("music", "谬·兹克"),
            ("school", "斯古尔"), ("speak", "斯比克"), ("stop", "斯达普"), ("settings", "瑟·丁兹"),
            ("water", "沃·德儿"), ("button", "巴·滕"), ("actor", "艾克·特儿"),
            ("long", "朗"), ("boy", "波伊"), ("world", "沃尔德"), ("apple", "艾·普尔")
        ] {
            let result = await offline.lookup(text: word, language: "en")
            try require(result?.guide?.chinese == expected, "Incorrect Mandarin approximation for \(word)")
        }
        try require(await offline.lookup(text: "Translation settings", language: "auto") == nil, "A phrase acquired a word guide")
        for word in ["Antigravity", "“anti-gravity!”"] {
            let result = await offline.lookup(text: word, language: "auto")
            try require(result?.value == "/ˌæntiˈɡɹævəti/" && result?.guide?.english == "an·tee·GRAV·uh·tee" &&
                        result?.guide?.chinese == "安·提·格拉·弗·提", "Missing or incorrect guide for \(word)")
        }
        try require(await offline.lookup(text: "Antigravity", language: "de") == nil, "Supplement bypassed language selection")
        try require(await offline.lookup(text: "antigravityxyz", language: "en") == nil, "Supplement matched an unknown word")
        try require(chinese?.guide == nil, "English guide appeared for Chinese")
        let licenseURL = bundledURL.deletingLastPathComponent().appendingPathComponent("LICENSE-CMUdict.txt")
        try require((try String(contentsOf: licenseURL, encoding: .utf8)).contains("Carnegie Mellon University"), "Bundled dictionary license is missing")
        return ["beginnerGuideAndSupplement": "passed", "mandarinApproximationAndStress": "passed", "singleWordsAndProse": "passed", "exactHeadwordAndIPAFields": "passed", "chinesePinyinAndPolyphonicWords": "passed",
                "traditionalFallback": "passed", "boundedHitAndMissCache": "passed", "cancelledLookup": "passed",
                "explicitLanguageRespected": "passed", "cmuPhonemesVariantsStressAndUnknowns": "passed", "unsortedUpstreamEntries": "passed",
                "bundledCMUDictionarySHA256": digest, "bundledLicense": "passed", "networkAndSpeech": "not used"]
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.word-pronunciation", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

private final class PronunciationLookupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func record(_ word: String) { lock.withLock { counts[word, default: 0] += 1 } }
    func count(_ word: String) -> Int { lock.withLock { counts[word, default: 0] } }
    var total: Int { lock.withLock { counts.values.reduce(0, +) } }
}
