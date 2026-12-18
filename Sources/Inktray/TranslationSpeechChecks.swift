import Foundation
import AVFoundation

/// Playback transitions use a fake backend: no sound, downloads or network.
@MainActor enum TranslationSpeechChecks {
    static func run() throws -> [String: Any] {
        let backend = FixtureSpeechBackend()
        let controller = TranslationSpeechController(backend: backend, detectLanguage: { _ in "en" })
        controller.toggle(text: " \n ", language: "auto", target: .source)
        try require(backend.requests.isEmpty && controller.activeTarget == nil && controller.error == nil,
                    "Whitespace started speech or displayed an error")

        controller.toggle(text: "  hello\n", language: "auto", target: .source)
        let source = backend.requests.last!
        try require(source.text == "hello" && source.voiceIdentifier == "en-us" && controller.activeTarget == .source,
                    "Source speech did not trim text or resolve its language")
        controller.toggle(text: "你好", language: "zh-Hans", target: .translation)
        let translated = backend.requests.last!
        try require(translated.voiceIdentifier == "zh-cn" && controller.activeTarget == .translation && backend.stopCount == 3,
                    "Switching panes did not stop the existing speech")
        backend.didFinish?(source.token)
        try require(controller.activeTarget == .translation, "An old completion cleared the new pane's speech")
        backend.didFinish?(translated.token)
        try require(controller.activeTarget == nil, "A current completion left the pane reading")

        controller.toggle(text: "hello", language: "en", target: .source)
        let beforeToggle = backend.requests.count
        let stopped = backend.requests.last!
        controller.toggle(text: "hello", language: "en", target: .source)
        try require(controller.activeTarget == nil && backend.requests.count == beforeToggle,
                    "Clicking the active read button queued another utterance")
        backend.didFinish?(stopped.token)
        try require(controller.activeTarget == nil, "A stopped utterance revived speech")

        controller.toggle(text: "hello", language: "en", target: .source)
        let synchronousStop = backend.requests.last!
        backend.onStop = { backend.didFinish?(synchronousStop.token) }
        controller.toggle(text: "你好", language: "zh-Hant", target: .translation)
        try require(controller.activeTarget == .translation && backend.requests.last?.voiceIdentifier == "zh-tw",
                    "Synchronous cancellation or traditional Chinese voice selection failed")
        backend.onStop = nil
        controller.stop()
        try require(controller.activeTarget == nil, "Lifecycle stop did not clear playback")

        controller.toggle(text: "bonjour", language: "fr", target: .source)
        try require(controller.activeTarget == nil && controller.error?.contains("朗读语音") == true,
                    "Missing language voice was silently replaced by another language")
        controller.clearError()
        try require(controller.error == nil, "Speech error could not be dismissed")

        backend.acceptSpeech = false
        controller.toggle(text: "hello", language: "en", target: .source)
        try require(controller.activeTarget == nil && controller.error?.contains("当前不可用") == true,
                    "A voice removed between enumeration and playback left an active state")

        let unknown = TranslationSpeechController(backend: FixtureSpeechBackend(), detectLanguage: { _ in nil })
        unknown.toggle(text: "4827", language: "auto", target: .source)
        try require(unknown.activeTarget == nil && unknown.error?.contains("无法确定") == true,
                    "Unknown automatic language silently used a voice")
        try require(TranslationSpeechLanguage.resolve(text: "hello", hint: "en", detector: { _ in "de" }) == "en",
                    "Detection overrode an explicitly selected language")

        let voices = [TranslationSpeechVoice(identifier: "us", language: "en-US", quality: 3),
                      TranslationSpeechVoice(identifier: "gb", language: "en-GB", quality: 0),
                      TranslationSpeechVoice(identifier: "de", language: "de-DE", quality: 3),
                      TranslationSpeechVoice(identifier: "hk", language: "zh-HK", quality: 3),
                      TranslationSpeechVoice(identifier: "tw", language: "zh-TW", quality: 0)]
        try require(TranslationSpeechLanguage.voice(for: "en-GB", from: voices)?.identifier == "gb",
                    "An exact region lost priority to a higher quality alternative")
        try require(TranslationSpeechLanguage.voice(for: "en-NZ", from: voices)?.identifier == "us",
                    "A regional voice could not fall back to the same language")
        try require(TranslationSpeechLanguage.voice(for: "ja", from: voices) == nil,
                    "Voice fallback crossed language families")
        try require(TranslationSpeechLanguage.voice(for: "zh-Hans", from: voices)?.identifier == "tw" &&
                    TranslationSpeechLanguage.voice(for: "zh-Hant", from: voices.filter { $0.identifier == "hk" }) == nil,
                    "Mandarin fallback incorrectly selected a Hong Kong voice")
        let voiceOptions = try checkVoiceOptions()

        return ["emptyInput": "passed", "sourceAndTranslationShareOneSession": "passed", "activeButtonStops": "passed",
                "staleCompletionIgnored": "passed", "synchronousCancellation": "passed", "lifecycleStop": "passed",
                "automaticAndExplicitLanguage": "passed", "missingVoiceAndPlaybackFailure": "passed",
                "languageAndRegionFallback": "passed", "mandarinDoesNotFallBackToCantonese": "passed",
                "voiceAndRateOptions": voiceOptions, "source": "injected speech backend; no audio or network"]
    }

    private static func checkVoiceOptions() throws -> [String: Any] {
        let backend = FixtureSpeechBackend()
        backend.voices = [
            TranslationSpeechVoice(identifier: "us-default", language: "en-US", quality: 1, name: "Samantha"),
            TranslationSpeechVoice(identifier: "us-enhanced", language: "en-US", quality: 2, name: "Voice 2"),
            TranslationSpeechVoice(identifier: "gb-default", language: "en-GB", quality: 1, name: "Daniel"),
            TranslationSpeechVoice(identifier: "gb-other", language: "en-GB", quality: 0, name: "Other"),
            TranslationSpeechVoice(identifier: "au-default", language: "en-AU", quality: 3, name: "Karen"),
            TranslationSpeechVoice(identifier: "zh-default", language: "zh-CN", quality: 1, name: "Tingting"),
            TranslationSpeechVoice(identifier: "zh-tw", language: "zh-TW", quality: 1, name: "Meijia")
        ]
        let controller = TranslationSpeechController(backend: backend, detectLanguage: { _ in "en" })
        var settings = TranslationSpeechSettings()
        try require(controller.availableVoices.count == 7 && controller.availableVoices.first?.name == "Samantha",
                    "Voice inventory lost names or was not loaded")
        try require(controller.resolvedLanguage(text: "hello", language: "auto") == "en" &&
                    controller.resolvedLanguage(text: "你好", language: "zh-Hans") == "zh-hans",
                    "Options did not use the playback language resolver")
        try require(controller.voicePreferenceKey(for: "EN_gb", settings: settings) == "en-US" &&
                    controller.voicePreferenceKey(for: "zh_hant", settings: settings) == "zh-Hant",
                    "Voice preference keys were not canonical or accent-specific")
        try require(controller.voices(for: "en", settings: settings).map(\.identifier) == ["us-enhanced", "us-default"],
                    "American options included other English regions or ignored voice quality")
        controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
        try require(backend.requests.last?.voiceIdentifier == "us-enhanced" &&
                    backend.requests.last?.rate == AVSpeechUtteranceDefaultSpeechRate,
                    "Automatic American voice or default speed did not reach playback")
        controller.stop()

        settings.voiceIdentifiers["en-US"] = "us-default"
        settings.voiceIdentifiers["en-GB"] = "gb-other"
        settings.englishAccent = .british; settings.rate = 1.5
        try require(controller.voices(for: "en", settings: settings).map(\.identifier) == ["gb-default", "gb-other"] &&
                    controller.voicePreferenceKey(for: "en", settings: settings) == "en-GB",
                    "British picker did not use the strict British voice pool")
        controller.toggle(text: "hello", language: "auto", target: .translation, settings: settings)
        try require(backend.requests.last?.voiceIdentifier == "gb-other" &&
                    backend.requests.last?.rate == AVSpeechUtteranceDefaultSpeechRate * 1.5,
                    "Explicit British voice and selected speed did not reach playback")
        controller.stop()
        controller.toggle(text: "Antigravity", language: "en", target: .source, settings: settings.slowAmerican)
        try require(backend.requests.last?.text == "Antigravity" && backend.requests.last?.voiceIdentifier == "us-default" &&
                    backend.requests.last?.rate == TranslationSpeechRate.value(for: 0.7) &&
                    settings.englishAccent == .british && settings.rate == 1.5, "Slow guide changed preferences or spoke respelled text")
        controller.stop()
        settings.englishAccent = .american
        controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
        try require(backend.requests.last?.voiceIdentifier == "us-default" && settings.voiceIdentifiers["en-GB"] == "gb-other",
                    "Changing accent lost the voice choice belonging to either region")
        controller.stop()

        settings.voiceIdentifiers["zh-Hans"] = "zh-default"
        controller.toggle(text: "你好", language: "zh-Hans", target: .translation, settings: settings)
        try require(backend.requests.last?.voiceIdentifier == "zh-default", "An English accent overrode the Chinese voice")
        controller.stop()
        for invalid in ["missing-voice", "gb-default", "zh-default"] {
            settings.voiceIdentifiers["en-US"] = invalid
            let previousRequests = backend.requests.count
            controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
            try require(controller.activeTarget == nil && backend.requests.count == previousRequests &&
                        controller.error?.contains("选择的声音当前不可用") == true,
                        "A stale or wrong-language explicit voice silently used another voice")
        }
        settings.voiceIdentifiers["en-US"] = nil
        settings.voiceIdentifiers["en-GB"] = nil
        settings.englishAccent = .british
        backend.voices.removeAll { $0.language == "en-GB" }
        let beforeMissingAccent = backend.requests.count
        controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
        try require(controller.activeTarget == nil && backend.requests.count == beforeMissingAccent &&
                    controller.error?.contains("英音") == true && controller.voices(for: "en", settings: settings).isEmpty,
                    "Missing British voice fell back to another English accent or remained in the picker")
        backend.voices.append(TranslationSpeechVoice(identifier: "gb-restored", language: "en-GB", name: "Daniel"))
        controller.refreshVoices()
        try require(controller.voices(for: "en", settings: settings).map(\.identifier) == ["gb-restored"],
                    "Refreshing voices did not expose a newly installed matching voice")
        controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
        try require(backend.requests.last?.voiceIdentifier == "gb-restored", "Playback did not use the refreshed inventory")
        controller.stop()

        let rates: [(Double, Float)] = [
            (0.5, AVSpeechUtteranceDefaultSpeechRate * 0.5),
            (1, AVSpeechUtteranceDefaultSpeechRate),
            (2, min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * 2)),
            (-100, AVSpeechUtteranceDefaultSpeechRate * 0.5),
            (100, min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * 2)),
            (.nan, AVSpeechUtteranceDefaultSpeechRate), (.infinity, AVSpeechUtteranceDefaultSpeechRate)
        ]
        for (multiplier, expected) in rates {
            try require(TranslationSpeechRate.value(for: multiplier) == expected, "Invalid speech rate escaped its supported range")
            settings.rate = multiplier
            controller.toggle(text: "hello", language: "en", target: .source, settings: settings)
            try require(backend.requests.last?.rate == expected, "Normalized speed did not reach the speech backend")
            controller.stop()
        }
        return ["voiceNamesAndInventory": "passed", "strictAmericanAndBritishPools": "passed",
                "perAccentVoiceMemory": "passed", "explicitSelection": "passed", "unavailableAndWrongLanguageVoiceRejected": "passed",
                "missingAccentDoesNotCrossRegions": "passed", "refreshInventory": "passed", "rateScaleAndClamping": "passed"]
    }

    static func runModelLifecycle(directory: URL) throws -> [String: Any] {
        let backend = FixtureSpeechBackend()
        let controller = TranslationSpeechController(backend: backend, detectLanguage: { _ in "en" })
        let model = AppModel(storeDirectory: directory.appendingPathComponent("speech-model-database"),
                             modelCredential: { _ in "" }, speech: controller)
        try require(model.speech === controller && model.error == nil, "AppModel did not use the injected speech controller")
        model.sourceText = "hello"
        model.sourceLanguage = "en"
        model.targetLanguage = "zh-Hans"
        model.translatedText = "你好"

        func readSource() {
            controller.toggle(text: model.sourceText, language: model.sourceLanguage, target: .source, settings: model.settings.speech)
        }
        func readTranslation() {
            controller.toggle(text: model.translatedText, language: model.targetLanguage, target: .translation, settings: model.settings.speech)
        }

        readSource()
        let originalSource = backend.requests.last!
        let beforeSourceChange = backend.stopCount
        model.sourceText = "hello world"
        try require(controller.activeTarget == nil && backend.stopCount == beforeSourceChange + 1 && model.translatedText.isEmpty,
                    "Editing the source left its old speech playing or kept the old translation")
        backend.didFinish?(originalSource.token)
        try require(controller.activeTarget == nil, "A source completion after editing restored playback")

        model.translatedText = "你好"
        readTranslation()
        let beforeTranslationChange = backend.stopCount
        model.translatedText = "您好"
        try require(controller.activeTarget == nil && backend.stopCount == beforeTranslationChange + 1,
                    "Updating the translation left its old speech playing")

        readSource()
        let beforeUnrelatedOutput = backend.stopCount
        model.translatedText = "另一条译文"
        try require(controller.activeTarget == .source && backend.stopCount == beforeUnrelatedOutput,
                    "An unrelated translation update interrupted the source audio")
        model.targetLanguage = "zh-Hant"
        try require(controller.activeTarget == .source && backend.stopCount == beforeUnrelatedOutput,
                    "Changing the output language interrupted the source audio")
        let currentSourceLanguage = model.sourceLanguage
        model.sourceLanguage = currentSourceLanguage
        model.page = .translation
        try require(controller.activeTarget == .source && backend.stopCount == beforeUnrelatedOutput,
                    "Assigning an unchanged language or page stopped the active source")
        model.sourceLanguage = "de"
        try require(controller.activeTarget == nil && backend.stopCount == beforeUnrelatedOutput + 1,
                    "Changing the source language did not stop source audio")

        model.translatedText = "您好"
        readTranslation()
        let beforeTargetLanguage = backend.stopCount
        model.targetLanguage = "zh-Hans"
        try require(controller.activeTarget == nil && backend.stopCount == beforeTargetLanguage + 1,
                    "Changing the target language did not stop translated audio")

        model.translatedText = "你好"
        readTranslation()
        let beforeOutputInvalidation = backend.stopCount
        model.sourceText = "new source"
        try require(model.translatedText.isEmpty && controller.activeTarget == nil && backend.stopCount == beforeOutputInvalidation + 1,
                    "Editing source text did not stop the translation it invalidated")

        model.sourceLanguage = "en"
        readSource()
        var navigationSawStoppedSpeech = false
        model.onNavigate = { navigationSawStoppedSpeech = controller.activeTarget == nil }
        let beforePageChange = backend.stopCount
        model.page = .settings
        try require(controller.activeTarget == nil && backend.stopCount == beforePageChange + 1 && navigationSawStoppedSpeech,
                    "Page navigation did not stop audio before changing windows")
        model.translatedText = "你好"
        readTranslation()
        let beforeReturnToTranslation = backend.stopCount
        model.page = .translation
        try require(controller.activeTarget == nil && backend.stopCount == beforeReturnToTranslation + 1,
                    "A later page change left translated audio playing")

        readSource()
        let beforeUnrelatedSettings = backend.stopCount
        model.settings.captureInfo.toggle()
        let unchangedSpeech = model.settings.speech
        model.settings.speech = unchangedSpeech
        try require(controller.activeTarget == .source && backend.stopCount == beforeUnrelatedSettings,
                    "Unrelated or unchanged settings interrupted speech")
        model.settings.speech.rate = 1.25
        try require(controller.activeTarget == nil && backend.stopCount == beforeUnrelatedSettings + 1,
                    "Changing speech speed left the previous playback active")
        readSource()
        try require(backend.requests.last?.rate == AVSpeechUtteranceDefaultSpeechRate * 1.25,
                    "The next playback ignored the model's selected speed")
        let beforeVoice = backend.stopCount
        model.settings.speech.voiceIdentifiers["en-US"] = "en-us"
        try require(controller.activeTarget == nil && backend.stopCount == beforeVoice + 1,
                    "Changing the selected voice did not stop the previous playback")
        readSource()
        let beforeAccent = backend.stopCount
        model.settings.speech.englishAccent = .british
        try require(controller.activeTarget == nil && backend.stopCount == beforeAccent + 1,
                    "Changing the English accent left the old accent playing")
        model.settings.speech.englishAccent = .american
        model.settings.speech.rate = 1
        readSource()
        let beforeEquivalentRate = backend.stopCount
        model.settings.speech.rate = .nan
        model.settings.speech.rate = 1
        try require(controller.activeTarget == .source && backend.stopCount == beforeEquivalentRate,
                    "A rate value equivalent after normalization interrupted playback")
        controller.stop()

        return ["injectedController": "passed", "sourceEditsStopSourceAndInvalidateOutput": "passed",
                "translationEditsStopTranslation": "passed", "translationUpdatesPreserveSourceAudio": "passed",
                "sourceAndTargetLanguageChanges": "passed", "unchangedValuesPreservePlayback": "passed",
                "pageChangeStopsBeforeNavigation": "passed", "voiceRateAndAccentChangesStopPlayback": "passed",
                "unrelatedAndEquivalentSettingsPreservePlayback": "passed", "newRateReachesNextPlayback": "passed",
                "source": "AppModel with injected speech backend; no audio or network"]
    }

    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "self-check.translation-speech", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}

@MainActor private final class FixtureSpeechBackend: TranslationSpeechBackend {
    struct Request {
        let text: String
        let voiceIdentifier: String
        let rate: Float
        let token: UUID
    }
    var voices = [TranslationSpeechVoice(identifier: "en-us", language: "en-US"),
                  TranslationSpeechVoice(identifier: "zh-cn", language: "zh-CN"),
                  TranslationSpeechVoice(identifier: "zh-tw", language: "zh-TW")]
    var didFinish: ((UUID) -> Void)?
    var requests: [Request] = []
    var stopCount = 0
    var acceptSpeech = true
    var onStop: (() -> Void)?
    func speak(text: String, voiceIdentifier: String, rate: Float, token: UUID) -> Bool {
        requests.append(Request(text: text, voiceIdentifier: voiceIdentifier, rate: rate, token: token))
        return acceptSpeech
    }
    func stop() { stopCount += 1; onStop?() }
}
