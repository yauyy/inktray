import Foundation

enum EnglishSpeechAccent: String, Codable, CaseIterable, Identifiable {
    case american, british
    var id: String { rawValue }
    var title: String { self == .american ? "美音" : "英音" }
    var languageCode: String { self == .american ? "en-US" : "en-GB" }
}

/// Reading preferences are shared by the two panes. Each language/accent keeps
/// its chosen voice so changing English accents does not discard either choice.
struct TranslationSpeechSettings: Codable, Equatable {
    var rate: Double = 1
    var englishAccent = EnglishSpeechAccent.american
    var voiceIdentifiers: [String: String] = [:]

    init() {}

    var slowAmerican: Self {
        var result = self
        result.englishAccent = .american
        result.rate = min(rate, 0.7)
        return result
    }

    var normalized: Self {
        var result = self
        result.rate = rate.isFinite ? min(2, max(0.5, rate)) : 1
        result.voiceIdentifiers = [:]
        for key in voiceIdentifiers.keys.sorted() {
            let language = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let identifier = voiceIdentifiers[key]!.trimmingCharacters(in: .whitespacesAndNewlines)
            if !language.isEmpty && !identifier.isEmpty { result.voiceIdentifiers[language] = identifier }
        }
        return result
    }

    private enum CodingKeys: String, CodingKey { case rate, englishAccent, voiceIdentifiers }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rate = (try? values.decode(Double.self, forKey: .rate)) ?? 1
        let accent = (try? values.decode(String.self, forKey: .englishAccent)) ?? "american"
        englishAccent = EnglishSpeechAccent(rawValue: accent) ?? .american
        voiceIdentifiers = (try? values.decode([String: String].self, forKey: .voiceIdentifiers)) ?? [:]
        self = normalized
    }

    func encode(to encoder: Encoder) throws {
        let value = normalized
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(value.rate, forKey: .rate)
        try values.encode(value.englishAccent.rawValue, forKey: .englishAccent)
        try values.encode(value.voiceIdentifiers, forKey: .voiceIdentifiers)
    }
}
