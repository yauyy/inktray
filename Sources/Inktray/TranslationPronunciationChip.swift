import SwiftUI
import Foundation

private typealias PronunciationChipState<Value> = SwiftUI.State<Value>

struct TranslationPronunciationReading: Equatable, Identifiable {
    let label: String
    let value: String
    let accent: EnglishSpeechAccent?
    var id: String { "\(accent?.rawValue ?? label):\(value)" }
    var shortLabel: String {
        switch accent { case .american: "美"; case .british: "英"; case nil: label }
    }
}

/// Split only dialects explicitly supplied by the dictionary. A single American
/// fallback must never acquire an invented British pronunciation in the UI.
enum TranslationPronunciationParser {
    static func readings(from pronunciation: WordPronunciation) -> [TranslationPronunciationReading] {
        let value = pronunciation.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return [] }
        let english = pronunciation.language.lowercased().split(separator: "-").first == "en"
        if english {
            let parts = value.components(separatedBy: " · ")
            let tagged = parts.compactMap(taggedReading)
            if tagged.count == parts.count, Set(tagged.compactMap(\.accent)).count == tagged.count {
                return tagged
            }
            if (pronunciation.label == "美音" || pronunciation.label == "英音"), isPhoneticField(value) {
                let accent: EnglishSpeechAccent = pronunciation.label == "美音" ? .american : .british
                return [TranslationPronunciationReading(label: accent.title, value: value, accent: accent)]
            }
        }
        return [TranslationPronunciationReading(label: pronunciation.label, value: value, accent: nil)]
    }

    private static func taggedReading(_ text: String) -> TranslationPronunciationReading? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let accent: EnglishSpeechAccent
        if text.hasPrefix("英 /") { accent = .british }
        else if text.hasPrefix("美 /") { accent = .american }
        else { return nil }
        let value = String(text.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPhoneticField(value) else { return nil }
        return TranslationPronunciationReading(label: accent.title, value: value, accent: accent)
    }
    private static func isPhoneticField(_ value: String) -> Bool {
        value.count > 2 && value.hasPrefix("/") && value.hasSuffix("/") &&
            !value.contains(" · ") && !value.contains("\n")
    }
}

struct TranslationPronunciationChips: View {
    let readings: [TranslationPronunciationReading]
    let activeIdentifier: String?
    let paneName: String
    let onRead: (TranslationPronunciationReading) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }
    @ViewBuilder private var buttons: some View {
        ForEach(readings) { reading in
            TranslationPronunciationChip(reading: reading, active: activeIdentifier == reading.id,
                                         paneName: paneName, onRead: { onRead(reading) })
        }
    }
}

private struct TranslationPronunciationChip: View {
    let reading: TranslationPronunciationReading
    let active: Bool
    let paneName: String
    let onRead: () -> Void
    @PronunciationChipState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onRead) {
            HStack(spacing: 6) {
                Text(reading.shortLabel).font(.system(size: 10, weight: .medium))
                    .foregroundStyle(active ? AppStyle.accent : Color.secondary)
                Text(reading.value).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(active ? AppStyle.accent : Color.primary.opacity(0.82))
                InterfaceIcon(symbol: active ? "stop.fill" : "speaker.wave.2", size: 14)
                    .foregroundStyle(active ? AppStyle.accent : Color.secondary)
                    .frame(width: 16, height: 18)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(active ? AppStyle.accent.opacity(0.10) : Color.primary.opacity(hovering ? 0.075 : 0.045), in: Capsule())
            .overlay(Capsule().strokeBorder(active ? AppStyle.accent.opacity(0.3) : Color.primary.opacity(0.06), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).interactivePointer()
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .help("\(reading.label)：\(reading.value) · \(active ? "停止朗读" : "点击朗读")")
        .accessibilityLabel("\(active ? "停止朗读" : "朗读")\(paneName)\(reading.label)")
        .accessibilityValue(active ? "正在朗读，\(reading.value)" : reading.value)
    }
}
