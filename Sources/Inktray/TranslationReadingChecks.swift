import AppKit
import SwiftUI

/// Generated text, local dictionaries and an injected speech backend only.
@MainActor enum TranslationReadingChecks {
    static func run(directory: URL) async throws -> [String: Any] {
        let wordReport = try await WordPronunciationChecks.run(directory: directory)
        let speechReport = try TranslationSpeechChecks.run()
        let lifecycleReport = try TranslationSpeechChecks.runModelLifecycle(directory: directory)
        let settingsReport = try TranslationSpeechSettingsChecks.run(directory: directory)
        let chipReport = try TranslationPronunciationChipChecks.run()
        let textViewReport = try TranslationViewChecks.run(directory: directory)
        let model = AppModel(storeDirectory: directory.appendingPathComponent("reading-layout-database"))
        model.settings.translation.model = "fixture-model"
        let cases = [("light", NSAppearance.Name.aqua, "hello", "你好"),
                     ("dark", .darkAqua, "hello", "你好"),
                     ("translation", .aqua, "Translation", "翻译"),
                     ("guide-settings", .darkAqua, "设置", "settings"),
                     ("guide", .aqua, "Antigravity", "反重力"),
                     ("guide-dark", .darkAqua, "反重力", "Antigravity")]
        for (name, appearance, source, translation) in cases {
            model.sourceText = source
            model.translatedText = translation
            _ = await WordPronunciationProvider.shared.lookup(text: source, language: model.sourceLanguage)
            _ = await WordPronunciationProvider.shared.lookup(text: translation, language: model.effectiveTargetLanguage)
            let host = NSHostingView(rootView: TranslationView(model: model))
            host.frame = name.hasPrefix("guide") ? CGRect(x: 0, y: 0, width: 620, height: 420)
                                                 : CGRect(x: 0, y: 0, width: 740, height: 500)
            host.appearance = NSAppearance(named: appearance)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // Allow the same cancellable word lookup used by the visible cards.
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw failure("Cannot render word pronunciation") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure("Cannot encode word pronunciation") }
            try png.write(to: directory.appendingPathComponent("translation-word-\(name).png"))
            window.contentView = nil
        }
        return ["wordPronunciation": wordReport, "speechPlayback": speechReport, "modelLifecycle": lifecycleReport, "speechSettings": settingsReport,
                "pronunciationChips": chipReport,
                "translationTextAndLayout": textViewReport, "wordSnapshots": cases.map { "translation-word-\($0.0).png" },
                "realAudioPlayback": "not executed by fixtures; verify with the native application"]
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.translation-reading", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
