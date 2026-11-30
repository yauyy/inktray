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
        model.sourceText = "hello"
        model.translatedText = "你好"
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let host = NSHostingView(rootView: TranslationView(model: model))
            host.frame = CGRect(x: 0, y: 0, width: 740, height: 500)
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
                "translationTextAndLayout": textViewReport, "wordSnapshots": ["translation-word-light.png", "translation-word-dark.png"],
                "realAudioPlayback": "not executed by fixtures; verify with the native application"]
    }
    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.translation-reading", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
