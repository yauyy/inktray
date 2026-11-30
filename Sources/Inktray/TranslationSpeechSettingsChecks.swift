import Foundation

/// Uses an isolated settings database and generated preferences only.
@MainActor enum TranslationSpeechSettingsChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let legacyObject: [String: Any] = [
            "translation": ["mode": "localService", "baseURL": "http://127.0.0.1:1234/v1", "model": "preserved-speech-fixture-model", "instruction": ""],
            "captureMainToolbar": false,
            "captureSideToolbar": true,
            "captureToolbar": [
                "mainItems": ["copy", "select", "shape"],
                "sideItems": ["refresh", "radius", "ocr", "translate"],
                "hiddenMainItems": ["pen"],
                "hiddenSideItems": ["ocr"]
            ]
        ]
        let migrated = try decode(legacyObject)
        try require(migrated.speech == TranslationSpeechSettings(), "Settings without speech preferences did not keep the original playback defaults")
        try requireLegacyValues(migrated)

        // A corrupt optional feature must not make the user's engine and toolbar
        // configuration unreadable. Null and wrong container types are realistic
        // legacy/import cases, unlike arbitrary invalid JSON for the whole file.
        let malformedValues: [Any] = [NSNull(), 42, "invalid speech settings", ["invalid"]]
        for malformed in malformedValues {
            var object = legacyObject
            object["speech"] = malformed
            let decoded = try decode(object)
            try require(decoded.speech == TranslationSpeechSettings(), "Malformed speech preferences did not fall back to defaults")
            try requireLegacyValues(decoded)
        }

        var futureObject = legacyObject
        futureObject["speech"] = [
            "rate": 1.35,
            "englishAccent": "future-accent",
            "voiceIdentifiers": ["en-US": "uninstalled-but-saved-voice"]
        ]
        let future = try decode(futureObject)
        try require(future.speech.englishAccent == .american && abs(future.speech.rate - 1.35) < 0.0001,
                    "An unknown accent lost otherwise valid speech preferences")
        try require(future.speech.voiceIdentifiers["en-US"] == "uninstalled-but-saved-voice",
                    "Decoding discarded a saved voice that is currently unavailable")
        try requireLegacyValues(future)

        var slow = TranslationSpeechSettings(); slow.rate = -8
        var fast = TranslationSpeechSettings(); fast.rate = 90
        var invalid = TranslationSpeechSettings(); invalid.rate = .nan
        var positiveInfinity = TranslationSpeechSettings(); positiveInfinity.rate = .infinity
        var negativeInfinity = TranslationSpeechSettings(); negativeInfinity.rate = -.infinity
        try require(slow.normalized.rate == 0.5 && fast.normalized.rate == 2,
                    "Saved playback speed did not stay inside the supported range")
        try require(invalid.normalized.rate == 1 && positiveInfinity.normalized.rate == 1 && negativeInfinity.normalized.rate == 1,
                    "Non-finite playback speed did not return to normal speed")

        var emptyVoices = TranslationSpeechSettings()
        emptyVoices.voiceIdentifiers = ["": "voice", " \n\t": "voice", "en-US": "", "en-GB": "  ", "zh-Hans": "saved-zh-voice"]
        try require(emptyVoices.normalized.voiceIdentifiers == ["zh-Hans": "saved-zh-voice"],
                    "Blank language keys or voice identifiers were retained")

        var speech = TranslationSpeechSettings()
        speech.rate = 1.35
        speech.englishAccent = .british
        speech.voiceIdentifiers = ["en-US": "fixture-us-voice", "en-GB": "fixture-gb-voice", "zh-Hans": "fixture-zh-voice"]
        let roundTrip = try JSONDecoder().decode(TranslationSpeechSettings.self, from: JSONEncoder().encode(speech))
        try require(roundTrip == speech, "Speech JSON did not preserve speed, accent and per-language voices")

        let database = directory.appendingPathComponent("speech-preferences-database", isDirectory: true)
        var settings = migrated
        settings.speech = speech
        do {
            let writer = try SettingsStore(directory: database)
            try writer.save(settings)
        }
        let reader = try SettingsStore(directory: database)
        var loaded = try reader.load()
        try require(loaded.speech == speech, "Reopening SQLite did not restore speech preferences")
        try requireLegacyValues(loaded)

        // Switching accent remembers each dialect's voice independently. A later
        // unrelated save must not reset those preferences or other languages.
        loaded.speech.englishAccent = .american
        loaded.speech.voiceIdentifiers["en-US"] = "replacement-us-voice"
        loaded.speech.rate = 0.85
        loaded.appearance = "dark"
        loaded.imageFormat = "jpg"
        try reader.save(loaded)
        let changed = try SettingsStore(directory: database).load()
        try require(changed.speech.englishAccent == .american && changed.speech.rate == 0.85 &&
                    changed.speech.voiceIdentifiers["en-US"] == "replacement-us-voice" &&
                    changed.speech.voiceIdentifiers["en-GB"] == "fixture-gb-voice" &&
                    changed.speech.voiceIdentifiers["zh-Hans"] == "fixture-zh-voice",
                    "Changing one dialect overwrote another dialect's or language's voice")
        try require(changed.appearance == "dark" && changed.imageFormat == "jpg", "An unrelated settings update was lost")
        try requireLegacyValues(changed)

        return ["legacyDefaultsPreserveEngineAndToolbar": "passed", "malformedSpeechIsIsolated": "passed",
                "unknownAccentAndUnavailableVoice": "passed", "rateBoundsAndNonFiniteValues": "passed",
                "blankVoiceEntries": "passed", "perLanguageJSONRoundTrip": "passed", "sqliteReopen": "passed",
                "independentUSAndUKVoices": "passed", "unrelatedSettingsSavePreservesSpeech": "passed",
                "source": "generated settings and isolated SQLite; no live preferences, audio or network"]
    }

    private static func decode(_ object: [String: Any]) throws -> UserSettings {
        try JSONDecoder().decode(UserSettings.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private static func requireLegacyValues(_ settings: UserSettings) throws {
        try require(settings.translation.model == "preserved-speech-fixture-model" &&
                    settings.translation.baseURL == "http://127.0.0.1:1234/v1" &&
                    !settings.captureMainToolbar && settings.captureSideToolbar,
                    "Speech migration changed existing engine or toolbar visibility")
        try require(Array(settings.captureToolbar.mainItems.prefix(3)) == [.copy, .select, .shape] &&
                    settings.captureToolbar.sideItems == [.refresh, .radius, .ocr, .translate] &&
                    settings.captureToolbar.hiddenMainItems == [.pen] && settings.captureToolbar.hiddenSideItems == [.ocr],
                    "Speech migration changed the user's toolbar order or hidden actions")
    }
    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "self-check.translation-speech-settings", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
