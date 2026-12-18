import Foundation
import CoreServices
import NaturalLanguage

struct WordPronunciation: Equatable, Sendable {
    let label: String
    let value: String
    /// Language of this dictionary reading, for matching the local speech voice.
    let language: String
    var guide: EnglishReadingGuide? = nil
}

/// Serial, offline dictionary work stays off the main actor. Both hits and misses
/// are bounded so editing a long document never grows an unbounded word cache.
actor WordPronunciationProvider {
    static let shared = WordPronunciationProvider()
    typealias DefinitionLookup = @Sendable (String) -> String?
    private struct Key: Hashable { let term: String; let language: String }
    private struct Cached { let result: WordPronunciation? }
    private let definitionLookup: DefinitionLookup
    private let cmuURL: URL?
    private var cmu: CMUPronunciationDictionary?
    private var supplement: CMUPronunciationDictionary?
    private var loadedCMU = false
    private var cache: [Key: Cached] = [:]
    private var cacheOrder: [Key] = []
    private let capacity: Int

    init(definitionLookup: @escaping DefinitionLookup = { WordPronunciationProvider.systemDefinition($0) },
         cmuURL: URL? = WordPronunciationProvider.bundledCMUURL, cacheCapacity: Int = 256) {
        self.definitionLookup = definitionLookup
        self.cmuURL = cmuURL
        capacity = max(1, cacheCapacity)
    }

    func lookup(text: String, language: String) async -> WordPronunciation? {
        guard !Task.isCancelled, let term = Self.normalizedTerm(text), Self.isLatinTerm(term) || Self.isHanTerm(term) else { return nil }
        let hint = language.lowercased()
        let key = Key(term: term, language: hint)
        if let cached = cache[key] { touch(key); return cached.result }
        let result: WordPronunciation?
        if Self.isHanTerm(term), hint == "auto" || hint.hasPrefix("zh") {
            // A high-confidence Japanese proper noun must not acquire a Mandarin
            // reading just because a Chinese dictionary also contains its kanji.
            if hint == "auto", Self.confidentOtherLanguage(term, allowed: ["zh-Hans", "zh-Hant"]) { result = nil }
            else { result = chineseReading(term) }
        } else if Self.isLatinTerm(term), hint == "auto" || hint.hasPrefix("en") {
            if hint == "auto", Self.confidentOtherLanguage(term, allowed: ["en"]) { result = nil }
            else { result = englishReading(term) }
        } else { result = nil }
        guard !Task.isCancelled else { return nil }
        cache[key] = Cached(result: result); touch(key)
        if cacheOrder.count > capacity, let oldest = cacheOrder.first { cacheOrder.removeFirst(); cache[oldest] = nil }
        return result
    }

    nonisolated static var bundledCMUURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Pronunciation/cmudict.dict")
    }

    /// Surrounding prose punctuation is harmless; internal whitespace, URLs,
    /// identifiers, digits and mixed-script content are not single dictionary words.
    nonisolated static func normalizedTerm(_ text: String) -> String? {
        var term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.count <= 96 else { return nil }
        let wrappers = CharacterSet(charactersIn: "\"“”‘’«»「」『』()（）[]{}.,!?，。！？:;：；")
        term = term.trimmingCharacters(in: wrappers).trimmingCharacters(in: .whitespacesAndNewlines)
        if term.hasPrefix("'"), term.hasSuffix("'"), term.count > 2 { term.removeFirst(); term.removeLast() }
        term = term.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‐", with: "-").replacingOccurrences(of: "‑", with: "-")
            .precomposedStringWithCanonicalMapping
        return term.isEmpty ? nil : term
    }

    nonisolated static func isSingleWord(_ text: String, language: String = "auto") -> Bool {
        guard let term = normalizedTerm(text) else { return false }
        if isLatinTerm(term) { return true }
        guard isHanTerm(term) else { return false }
        let tokenizer = NLTokenizer(unit: .word); tokenizer.string = term
        if language.hasPrefix("zh") || language == "auto" { tokenizer.setLanguage(.simplifiedChinese) }
        let tokens = tokenizer.tokens(for: term.startIndex..<term.endIndex)
        return tokens.count == 1 && tokens[0] == term.startIndex..<term.endIndex
    }

    nonisolated private static func isLatinTerm(_ term: String) -> Bool {
        guard term.count <= 64, !term.isEmpty else { return false }
        var previousWasLetter = false
        for scalar in term.unicodeScalars {
            if isLatin(scalar) { previousWasLetter = true }
            else if CharacterSet.nonBaseCharacters.contains(scalar), previousWasLetter { continue }
            else if scalar == "'" || scalar == "-" {
                guard previousWasLetter else { return false }; previousWasLetter = false
            } else { return false }
        }
        return previousWasLetter
    }
    nonisolated private static func isLatin(_ scalar: Unicode.Scalar) -> Bool {
        CharacterSet.letters.contains(scalar) && (scalar.value <= 0x024F || (0x1E00...0x1EFF).contains(scalar.value))
    }
    nonisolated private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value) ||
        (0xF900...0xFAFF).contains(scalar.value) || (0x20000...0x323AF).contains(scalar.value)
    }
    nonisolated private static func isHanTerm(_ term: String) -> Bool {
        !term.isEmpty && term.count <= 12 && term.unicodeScalars.allSatisfy(isHan)
    }
    nonisolated private static func confidentOtherLanguage(_ text: String, allowed: Set<String>) -> Bool {
        let recognizer = NLLanguageRecognizer(); recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first else { return false }
        // Short-word guesses are often weak (record→Portuguese, apple→Turkish).
        // Preserve only strong evidence for the other languages exposed in the UI.
        let other = Set(["fr", "de", "ja", "ko", "zh-Hans", "zh-Hant"])
        return other.contains(best.key.rawValue) && !allowed.contains(best.key.rawValue) && best.value >= 0.60
    }
    nonisolated private static func systemDefinition(_ term: String) -> String? {
        DCSCopyTextDefinition(nil, term as CFString, CFRange(location: 0, length: (term as NSString).length))?.takeRetainedValue() as String?
    }
    private func touch(_ key: Key) { cacheOrder.removeAll { $0 == key }; cacheOrder.append(key) }

    private func englishReading(_ term: String) -> WordPronunciation? {
        let system = definitionLookup(term).flatMap { Self.englishIPA(term: term, definition: $0) }
        if !loadedCMU {
            loadedCMU = true
            cmu = cmuURL.flatMap(CMUPronunciationDictionary.init(url:))
            if let cmuURL {
                supplement = CMUPronunciationDictionary(url: cmuURL.deletingLastPathComponent().appendingPathComponent("supplement.dict"))
            }
        }
        let word = term.lowercased()
        var entries = cmu?.pronunciations(for: word) ?? []
        if entries.isEmpty { entries = supplement?.pronunciations(for: word) ?? [] }
        var seen = Set<String>()
        let readings = entries.compactMap(CMUPhonemes.reading).filter { seen.insert($0.ipa).inserted }
        guard let first = readings.first else { return system }
        if var system {
            // Match the system's first US variant when possible (e.g. read, record).
            let american = system.value.components(separatedBy: "美 /").last ?? system.value
            let ipa = american.prefix { $0 != "," }.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let match = readings.first {
                $0.ipa.replacingOccurrences(of: "ɹ", with: "r").replacingOccurrences(of: "ɚ", with: "ər") == ipa
            }
            system.guide = (match ?? first).guide
            return system
        }
        return WordPronunciation(label: "美音", value: readings.prefix(3).map { "/\($0.ipa)/" }.joined(separator: "，"),
                                 language: "en", guide: first.guide)
    }

    /// Only the headword's first pronunciation field is used, never a phonetic
    /// fragment belonging to a translation or an example elsewhere in the entry.
    nonisolated static func englishIPA(term: String, definition: String) -> WordPronunciation? {
        let fields = definition.components(separatedBy: "|")
        guard fields.count >= 3, matchesEnglishHeadword(fields[0], term: term) else { return nil }
        let field = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !field.isEmpty, field.count <= 240, !field.unicodeScalars.contains(where: isHan) else { return nil }
        if let range = field.range(of: "BrE ") {
            let rest = String(field[range.upperBound...])
            let parts = rest.components(separatedBy: ", AmE ")
            let british = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard validIPA(british) else { return nil }
            var value = "英 /\(british)/"
            if parts.count == 2 {
                let american = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard validIPA(american) else { return nil }
                value += " · 美 /\(american)/"
            }
            return WordPronunciation(label: "音标", value: value, language: "en")
        }
        if field.hasPrefix("AmE ") {
            let value = String(field.dropFirst(4))
            return validIPA(value) ? WordPronunciation(label: "美音", value: "/\(value)/", language: "en") : nil
        }
        // Oxford's English-only dictionary can omit dialect labels. Require an
        // actual IPA sign so an ordinary English definition is not called IPA.
        let signs = CharacterSet(charactersIn: "ˈˌːəɪʊɛæɑɒɔɜɝɚʌθðʃʒŋɡɹʔ")
        guard field.unicodeScalars.contains(where: signs.contains), validIPA(field) else { return nil }
        return WordPronunciation(label: "音标", value: "/\(field)/", language: "en")
    }
    nonisolated private static func validIPA(_ value: String) -> Bool {
        let punctuation = CharacterSet(charactersIn: "ˈˌːˑ., ()-ɡɹʔ")
        return !value.isEmpty && value.count <= 160 && value.unicodeScalars.allSatisfy {
            isLatin($0) || (0x0250...0x02AF).contains($0.value) || CharacterSet.nonBaseCharacters.contains($0) || punctuation.contains($0)
        }
    }
    nonisolated private static func matchesEnglishHeadword(_ head: String, term: String) -> Bool {
        func normalized(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "-", with: " ").lowercased()
        }
        let head = normalized(head), term = normalized(term)
        guard head.hasPrefix(term) else { return false }
        if head == term { return true }
        let suffix = String(head.dropFirst(term.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard head.dropFirst(term.count).first?.isWhitespace == true else { return false }
        // Oxford can put a homograph number or its first POS before the IPA.
        // A longer phrase with the same prefix is a different headword.
        let pattern = #"^(?:[0-9]+)?(?:\s*[a-z]\.\s*(?:noun|verb|transitive verb|intransitive verb|adjective|adverb|pronoun|preposition|conjunction|determiner|exclamation|interjection|abbreviation))?$"#
        return !suffix.isEmpty && suffix.range(of: pattern, options: .regularExpression) != nil
    }

    private func chineseReading(_ term: String) -> WordPronunciation? {
        var variants = [term]
        if let simplified = term.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false), simplified != term { variants.append(simplified) }
        for variant in variants {
            guard let definition = definitionLookup(variant), let pinyin = Self.chinesePinyin(term: variant, definition: definition) else { continue }
            return WordPronunciation(label: "拼音", value: pinyin, language: "zh-Hans")
        }
        return nil
    }
    nonisolated static func chinesePinyin(term: String, definition: String) -> String? {
        let fields = definition.components(separatedBy: "|")
        if fields.count >= 3 {
            let headHan = String(String.UnicodeScalarView(fields[0].unicodeScalars.filter(isHan)))
            let reading = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if headHan == term, validPinyin(reading) { return reading.replacingOccurrences(of: "ɡ", with: "g") }
        }
        guard definition.hasPrefix(term) else { return nil }
        let suffix = definition.dropFirst(term.count)
        guard suffix.first?.isWhitespace == true else { return nil }
        let prefix = String(suffix.unicodeScalars.prefix { scalar in
            isLatin(scalar) || scalar == "ɡ" || CharacterSet.nonBaseCharacters.contains(scalar) ||
            CharacterSet.whitespaces.contains(scalar) || "'’012345-".unicodeScalars.contains(scalar)
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        let reading = prefix.split(whereSeparator: \.isWhitespace).prefix(while: { validPinyin(String($0)) }).joined(separator: " ")
        return validPinyin(reading) ? reading.replacingOccurrences(of: "ɡ", with: "g") : nil
    }
    nonisolated private static func validPinyin(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 80, text.unicodeScalars.allSatisfy({
            isLatin($0) || $0 == "ɡ" || CharacterSet.nonBaseCharacters.contains($0) || " '’012345-".unicodeScalars.contains($0)
        }) else { return false }
        let tones: Set<UInt32> = [0x0300, 0x0301, 0x0304, 0x030C]
        let neutral = Set(["a", "o", "e", "de", "di", "ma", "ba", "ne", "le", "zi", "men", "zhe", "ge", "me", "wa", "la", "yo", "n", "ng"])
        return text.lowercased().split(separator: " ").allSatisfy { part in
            part.decomposedStringWithCanonicalMapping.unicodeScalars.contains(where: { tones.contains($0.value) }) || neutral.contains(String(part))
        }
    }
}

/// Index line offsets once, retaining mapped bytes rather than allocating every
/// pronunciation's tokens. Sorting the index also handles upstream out-of-order
/// entries without altering the pinned source dictionary.
struct CMUPronunciationDictionary {
    private let data: Data
    private let starts: [Int]
    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return nil }
        self.data = data
        starts = Self.sortedOffsets(data)
    }
    init(contents: String) { data = Data(contents.utf8); starts = Self.sortedOffsets(data) }
    func pronunciations(for word: String) -> [[String]] {
        var low = 0, high = starts.count
        while low < high {
            let middle = low + (high - low) / 2
            if Self.key(line(at: starts[middle]).text) < word { low = middle + 1 }
            else { high = middle }
        }
        var result: [[String]] = [], position = low
        while position < starts.count, result.count < 8 {
            let line = line(at: starts[position])
            guard Self.key(line.text) == word else { break }
            let fields = line.text.split(whereSeparator: { $0 == " " || $0 == "\t" })
            let phones = fields.dropFirst().prefix(while: { !$0.hasPrefix("#") }).map(String.init)
            if !phones.isEmpty { result.append(phones) }
            position += 1
        }
        return result
    }
    private static func key(_ line: String) -> String {
        let raw = String(line.prefix(while: { $0 != " " && $0 != "\t" }))
        if let range = raw.range(of: #"\([0-9]+\)$"#, options: .regularExpression) { return String(raw[..<range.lowerBound]) }
        return raw
    }
    private static func sortedOffsets(_ data: Data) -> [Int] {
        var entries: [(String, Int)] = []
        var start = 0
        for index in data.indices where data[index] == 10 {
            if start < index {
                let text = String(decoding: data[start..<index], as: UTF8.self)
                entries.append((key(text), start))
            }
            start = index + 1
        }
        if start < data.count { entries.append((key(String(decoding: data[start...], as: UTF8.self)), start)) }
        entries.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        return entries.map(\.1)
    }
    private func line(at index: Int) -> (start: Int, end: Int, text: String) {
        var start = min(index, data.count - 1), end = min(index, data.count - 1)
        while start > 0, data[start - 1] != 10 { start -= 1 }
        while end < data.count, data[end] != 10 { end += 1 }
        return (start, end, String(decoding: data[start..<end], as: UTF8.self))
    }
}

enum CMUPhonemes {
    private static let phones = ["AA":"ɑ", "AE":"æ", "AH":"ʌ", "AO":"ɔ", "AW":"aʊ", "AY":"aɪ", "B":"b", "CH":"tʃ", "D":"d", "DH":"ð", "EH":"ɛ", "ER":"ɝ", "EY":"eɪ", "F":"f", "G":"ɡ", "HH":"h", "IH":"ɪ", "IY":"i", "JH":"dʒ", "K":"k", "L":"l", "M":"m", "N":"n", "NG":"ŋ", "OW":"oʊ", "OY":"ɔɪ", "P":"p", "R":"ɹ", "S":"s", "SH":"ʃ", "T":"t", "TH":"θ", "UH":"ʊ", "UW":"u", "V":"v", "W":"w", "Y":"j", "Z":"z", "ZH":"ʒ"]
    private static let onsets = Set(["B", "CH", "D", "DH", "F", "G", "HH", "JH", "K", "L", "M", "N", "P", "R", "S", "SH", "T", "TH", "V", "W", "Y", "Z", "ZH",
        "B L", "B R", "B Y", "D R", "D W", "D Y", "F L", "F R", "F Y", "G L", "G R", "G W", "G Y", "K L", "K R", "K W", "K Y", "P L", "P R", "P Y", "T R", "T W", "T Y", "S K", "S L", "S M", "S N", "S P", "S T", "S W", "S F", "SH R", "TH R", "TH W", "TH Y", "HH Y", "M Y", "N Y", "V Y", "Z W",
        "S P L", "S P R", "S P Y", "S T R", "S T W", "S K L", "S K R", "S K W", "S K Y"])
    private static let vowelPhones = Set(["AA", "AE", "AH", "AO", "AW", "AY", "EH", "ER", "EY", "IH", "IY", "OW", "OY", "UH", "UW"])
    static func ipa(_ tokens: [String]) -> String? {
        reading(tokens)?.ipa
    }

    static func reading(_ tokens: [String]) -> (ipa: String, guide: EnglishReadingGuide)? {
        guard !tokens.isEmpty, tokens.count <= 80 else { return nil }
        let bases = tokens.map { $0.trimmingCharacters(in: .decimalDigits) }
        guard bases.allSatisfy({ phones[$0] != nil }) else { return nil }
        guard tokens.indices.allSatisfy({ index in
            if vowelPhones.contains(bases[index]) { return ["0", "1", "2"].contains(String(tokens[index].last!)) && tokens[index] == bases[index] + String(tokens[index].last!) }
            return tokens[index] == bases[index]
        }) else { return nil }
        let vowels = tokens.indices.filter { tokens[$0].last?.isNumber == true }
        guard !vowels.isEmpty else { return nil }
        var starts = [0]
        for (previous, vowel) in zip(vowels, vowels.dropFirst()) {
            let onset = ((previous + 1)..<vowel).first { onsets.contains(bases[$0..<vowel].joined(separator: " ")) }
            starts.append(onset ?? vowel)
        }
        starts.append(tokens.count)
        var ipa = ""
        var guide = EnglishReadingGuide()
        for (index, vowel) in vowels.enumerated() {
            let range = starts[index]..<starts[index + 1]
            let stressed = tokens[vowel].hasSuffix("1")
            if vowels.count > 1 {
                if stressed { ipa += "ˈ" }
                else if tokens[vowel].hasSuffix("2") { ipa += "ˌ" }
            }
            for i in range {
                switch tokens[i] {
                case "AH0": ipa += "ə"
                case "ER0": ipa += "ɚ"
                default: ipa += phones[bases[i]]!
                }
            }
            guide.append(onset: bases[range.lowerBound..<vowel], vowel: tokens[vowel],
                         coda: bases[(vowel + 1)..<range.upperBound], stressed: stressed && vowels.count > 1)
        }
        return (ipa, guide)
    }
}
