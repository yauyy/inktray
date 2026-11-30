import AVFoundation
import Combine
import Foundation
import NaturalLanguage

enum TranslationSpeechTarget: Equatable {
    case source, translation
}

struct TranslationSpeechVoice: Equatable {
    let identifier: String
    let language: String
    var quality = 0
    var name = ""
}

/// The controller owns one playback session shared by the two translation panes.
/// A small backend boundary keeps its cancellation rules testable without audio.
@MainActor protocol TranslationSpeechBackend: AnyObject {
    var voices: [TranslationSpeechVoice] { get }
    var didFinish: ((UUID) -> Void)? { get set }
    func speak(text: String, voiceIdentifier: String, rate: Float, token: UUID) -> Bool
    func stop()
}

@MainActor final class TranslationSpeechController: ObservableObject {
    @Published private(set) var activeTarget: TranslationSpeechTarget?
    @Published private(set) var activeVoicePreferenceKey: String?
    @Published private(set) var error: String?
    @Published private(set) var availableVoices: [TranslationSpeechVoice] = []
    private var activeToken: UUID?
    private let backend: any TranslationSpeechBackend
    private let detectLanguage: (String) -> String?

    init(backend: (any TranslationSpeechBackend)? = nil,
         detectLanguage: @escaping (String) -> String? = TranslationSpeechLanguage.detect) {
        self.backend = backend ?? SystemTranslationSpeechBackend()
        self.detectLanguage = detectLanguage
        self.backend.didFinish = { [weak self] token in
            guard let self, activeToken == token else { return }
            activeToken = nil; activeTarget = nil; activeVoicePreferenceKey = nil
        }
        refreshVoices()
    }

    func refreshVoices() {
        var identifiers = Set<String>()
        availableVoices = backend.voices.filter { !$0.identifier.isEmpty && identifiers.insert($0.identifier).inserted }
    }

    func resolvedLanguage(text: String, language: String) -> String? {
        TranslationSpeechLanguage.resolve(text: text, hint: language, detector: detectLanguage)
    }

    func voicePreferenceKey(for language: String, settings: TranslationSpeechSettings) -> String {
        let canonical = TranslationSpeechLanguage.canonical(language)
        if canonical.split(separator: "-").first == "en" { return settings.englishAccent.languageCode }
        return canonical
    }

    /// The same candidates drive the picker and playback. An English accent is
    /// an exact region choice, rather than a same-language fallback preference.
    func voices(for language: String, settings: TranslationSpeechSettings) -> [TranslationSpeechVoice] {
        let requested = voicePreferenceKey(for: language, settings: settings)
        var candidates = availableVoices
        if requested == "en-US" || requested == "en-GB" {
            candidates = candidates.filter { TranslationSpeechLanguage.canonical($0.language) == requested }
        }
        return TranslationSpeechLanguage.rankedVoices(for: requested, from: candidates)
    }

    func toggle(text: String, language: String, target: TranslationSpeechTarget,
                settings: TranslationSpeechSettings = TranslationSpeechSettings()) {
        error = nil
        if activeTarget == target { stop(); return }
        stop()
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        guard let resolved = resolvedLanguage(text: content, language: language) else {
            error = "无法确定朗读语言，请先选择原文语言。"
            return
        }
        refreshVoices()
        let preferences = settings.normalized
        let key = voicePreferenceKey(for: resolved, settings: preferences)
        let candidates = voices(for: resolved, settings: preferences)
        let saved = preferences.voiceIdentifiers[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let voice: TranslationSpeechVoice
        if !saved.isEmpty {
            guard let selected = candidates.first(where: { $0.identifier == saved }) else {
                error = "为\(languageName(key))选择的声音当前不可用。请在朗读选项中重新选择声音，或在 macOS 系统设置中下载对应语音。"
                return
            }
            voice = selected
        } else {
            guard let selected = candidates.first else {
                error = "此 Mac 尚无可用的\(languageName(key))朗读语音。请在 macOS 系统设置中下载对应语言的语音后重试。"
                return
            }
            voice = selected
        }
        let token = UUID()
        activeToken = token; activeTarget = target; activeVoicePreferenceKey = key
        guard backend.speak(text: content, voiceIdentifier: voice.identifier,
                            rate: TranslationSpeechRate.value(for: preferences.rate), token: token) else {
            guard activeToken == token else { return }
            activeToken = nil; activeTarget = nil; activeVoicePreferenceKey = nil
            error = "所选朗读语音当前不可用，请检查 macOS 的语音下载状态后重试。"
            return
        }
    }

    func stop() {
        // Invalidate first: stopping may synchronously deliver an old cancellation.
        activeToken = nil; activeTarget = nil; activeVoicePreferenceKey = nil
        backend.stop()
    }

    func clearError() { error = nil }

    private func languageName(_ key: String) -> String {
        if key == "en-US" { return "美音（美国英语）" }
        if key == "en-GB" { return "英音（英国英语）" }
        return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: key) ?? key
    }
}

enum TranslationSpeechRate {
    /// A UI rate scale around the system default; speech duration is not linear.
    static func value(for multiplier: Double) -> Float {
        let scale = multiplier.isFinite ? min(2, max(0.5, multiplier)) : 1
        return min(AVSpeechUtteranceMaximumSpeechRate,
                   max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * Float(scale)))
    }
}

enum TranslationSpeechLanguage {
    static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }

    static func resolve(text: String, hint: String, detector: (String) -> String?) -> String? {
        let explicit = normalized(hint)
        if !explicit.isEmpty && explicit != "auto" { return explicit }
        guard let detected = detector(text) else { return nil }
        let value = normalized(detected)
        return value.isEmpty || value == "und" || value == "auto" ? nil : value
    }

    /// Keep script/region preferences, then accept another voice of the same
    /// language. Hong Kong/Macau Chinese voices are not Mandarin fallbacks.
    static func voice(for language: String, from voices: [TranslationSpeechVoice]) -> TranslationSpeechVoice? {
        rankedVoices(for: language, from: voices).first
    }

    static func rankedVoices(for language: String, from voices: [TranslationSpeechVoice]) -> [TranslationSpeechVoice] {
        let requested = normalized(language)
        let base = requested.split(separator: "-").first.map(String.init) ?? requested
        let preferences: [String]
        switch requested {
        case "zh", "zh-hans": preferences = ["zh-cn", "zh-sg", "zh-hans", "zh-tw", "zh-hant"]
        case "zh-hant": preferences = ["zh-tw", "zh-hant", "zh-cn", "zh-sg", "zh-hans"]
        case "en": preferences = ["en-us", "en-gb", "en-au"]
        case "ja": preferences = ["ja-jp"]
        case "ko": preferences = ["ko-kr"]
        case "fr": preferences = ["fr-fr", "fr-ca"]
        case "de": preferences = ["de-de", "de-at", "de-ch"]
        default: preferences = [requested]
        }
        let ranked = voices.filter { voice in
            let tag = normalized(voice.language)
            guard tag.split(separator: "-").first.map(String.init) == base else { return false }
            if base == "zh", !["zh-hk", "zh-mo"].contains(requested), ["zh-hk", "zh-mo"].contains(tag) { return false }
            return true
        }.sorted { lhs, rhs in
            let left = preferences.firstIndex(of: normalized(lhs.language)) ?? preferences.count
            let right = preferences.firstIndex(of: normalized(rhs.language)) ?? preferences.count
            if left != right { return left < right }
            if lhs.quality != rhs.quality { return lhs.quality > rhs.quality }
            let leftNatural = lhs.identifier.hasPrefix("com.apple.voice.")
            let rightNatural = rhs.identifier.hasPrefix("com.apple.voice.")
            if leftNatural != rightNatural { return leftNatural }
            if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return lhs.identifier < rhs.identifier
        }
        return ranked
    }

    static func canonical(_ language: String) -> String {
        normalized(language).split(separator: "-").enumerated().map { index, component in
            let value = String(component)
            if index == 0 { return value }
            if value.count == 4 { return value.prefix(1).uppercased() + value.dropFirst() }
            if value.count == 2 || value.count == 3 && value.allSatisfy(\.isNumber) { return value.uppercased() }
            return value
        }.joined(separator: "-")
    }

    private static func normalized(_ language: String) -> String {
        language.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-").lowercased()
    }
}

/// Use only installed Apple system voices. Third-party providers, novelty and
/// personal voices are excluded; this never requests personal-voice access.
@MainActor private final class SystemTranslationSpeechBackend: NSObject, TranslationSpeechBackend, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var utteranceTokens: [ObjectIdentifier: UUID] = [:]
    var didFinish: ((UUID) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var voices: [TranslationSpeechVoice] {
        AVSpeechSynthesisVoice.speechVoices().compactMap { voice in
            guard voice.identifier.hasPrefix("com.apple."),
                  !voice.voiceTraits.contains(.isPersonalVoice), !voice.voiceTraits.contains(.isNoveltyVoice),
                  AVSpeechSynthesisVoice(identifier: voice.identifier) != nil else { return nil }
            return TranslationSpeechVoice(identifier: voice.identifier, language: voice.language,
                                          quality: Int(voice.quality.rawValue), name: voice.name)
        }
    }

    func speak(text: String, voiceIdentifier: String, rate: Float, token: UUID) -> Bool {
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) else { return false }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
        utteranceTokens[ObjectIdentifier(utterance)] = token
        synthesizer.speak(utterance)
        return true
    }

    func stop() {
        utteranceTokens.removeAll()
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(utterance)
    }

    nonisolated private func completed(_ utterance: AVSpeechUtterance) {
        // Retain the callback's utterance until its queued completion is handled.
        // A stopped utterance's address must not be reused by a newer request.
        Task { @MainActor [weak self, utterance] in
            guard let self else { return }
            withExtendedLifetime(utterance) {
                guard let token = self.utteranceTokens.removeValue(forKey: ObjectIdentifier(utterance)) else { return }
                self.didFinish?(token)
            }
        }
    }
}
