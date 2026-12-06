import SwiftUI
import Foundation

private typealias ViewState<Value> = SwiftUI.State<Value>

/// A small anchored popover keeps playback preferences next to the read button.
struct TranslationSpeechOptions: View {
    @ObservedObject var speech: TranslationSpeechController
    @Binding var settings: TranslationSpeechSettings
    let text: String
    let language: String
    let paneName: String
    var onSettingsChanged: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @ViewState private var savedRate: Double = 1

    private var resolvedLanguage: String? { speech.resolvedLanguage(text: text, language: language) }
    private var isEnglish: Bool { resolvedLanguage?.lowercased().split(separator: "-").first == "en" }
    private var languageName: String {
        guard let resolvedLanguage else { return "自动检测" }
        let base = String(resolvedLanguage.split(separator: "-").first ?? Substring(resolvedLanguage))
        return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: base) ?? resolvedLanguage
    }
    private var voices: [TranslationSpeechVoice] {
        guard let resolvedLanguage else { return [] }
        return speech.voices(for: resolvedLanguage, settings: settings)
    }
    private var preferenceKey: String? {
        resolvedLanguage.map { speech.voicePreferenceKey(for: $0, settings: settings) }
    }
    private var selectedIdentifier: String { preferenceKey.flatMap { settings.voiceIdentifiers[$0] } ?? "" }
    private var selectedVoiceUnavailable: Bool {
        !selectedIdentifier.isEmpty && !voices.contains { $0.identifier == selectedIdentifier }
    }
    private var selectedVoiceTitle: String {
        if let voice = voices.first(where: { $0.identifier == selectedIdentifier }) { return voiceTitle(voice) }
        if selectedVoiceUnavailable { return "已保存的声音（当前不可用）" }
        return voices.isEmpty ? "暂无可用声音" : "自动选择"
    }
    private var rateLabel: String { String(format: "%.2f×", settings.normalized.rate) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(paneName)朗读").font(AppStyle.Fonts.heading)
                    Text(languageName).font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                }
                Spacer()
                IconButton(symbol: "xmark", title: "关闭朗读选项") { dismiss() }
            }
            if isEnglish {
                SettingsTabs(title: "英语口音", selection: accentBinding,
                             options: EnglishSpeechAccent.allCases.map { SettingsTab(value: $0, title: $0.title) })
            }
            VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
                HStack {
                    Text("声音").font(AppStyle.Fonts.button)
                    Spacer()
                    IconButton(symbol: "arrow.triangle.2.circlepath", title: "刷新声音列表") { speech.refreshVoices() }
                }
                AppChoiceMenu(title: "\(paneName)朗读声音", value: selectedVoiceTitle) {
                    Picker("朗读声音", selection: voiceBinding) {
                        Text(voices.isEmpty ? "暂无可用声音" : "自动选择").tag("")
                        if selectedVoiceUnavailable {
                            Text("已保存的声音（当前不可用）").tag(selectedIdentifier)
                        }
                        ForEach(voices, id: \.identifier) { voice in
                            Text(voiceTitle(voice)).tag(voice.identifier)
                        }
                    }.pickerStyle(.inline)
                }
                .id(preferenceKey)
                .disabled(preferenceKey == nil || (voices.isEmpty && selectedIdentifier.isEmpty))
                .accessibilityLabel("\(paneName)朗读声音")
                if selectedVoiceUnavailable {
                    Text("所选声音当前不可用，请重新选择或改为自动选择。")
                        .font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if voices.isEmpty {
                    Text(missingVoiceMessage)
                        .font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                HStack(spacing: 8) {
                    Text("语速").font(AppStyle.Fonts.button)
                    Spacer()
                    Text(rateLabel).font(AppStyle.Fonts.compact.monospacedDigit()).foregroundStyle(.secondary)
                    Button("恢复 1×") {
                        settings.rate = 1
                        saveRateIfNeeded()
                    }.appActionButton()
                        .disabled(abs(settings.normalized.rate - 1) < 0.001)
                }
                ControlSlider(value: $settings.rate, range: 0.5...2, step: 0.05, label: "朗读语速", onAdjustmentEnded: saveRateIfNeeded)
                HStack {
                    Text("0.5× · 慢")
                    Spacer()
                    Text("快 · 2×")
                }.font(AppStyle.Fonts.caption).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                Text("语速与口音两侧共用，声音按语言记忆。")
                Text("调整会停止当前朗读，下次播放时生效。")
            }.font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(AppStyle.Space.lg).frame(width: 320)
        .modifier(KeyboardFocusPresentation())
        .onAppear {
            savedRate = settings.normalized.rate
            speech.refreshVoices()
        }
        .onDisappear { saveRateIfNeeded() }
    }

    private var accentBinding: Binding<EnglishSpeechAccent> {
        Binding(get: { settings.englishAccent }, set: { accent in
            guard accent != settings.englishAccent else { return }
            settings.englishAccent = accent
            onSettingsChanged()
        })
    }
    private var voiceBinding: Binding<String> {
        // A native picker can deliver its previous selection during a rebuild.
        // Bind that picker instance to one language key and its own candidates.
        let key = preferenceKey
        let candidateIdentifiers = Set(voices.map(\.identifier))
        return Binding(get: { key.flatMap { settings.voiceIdentifiers[$0] } ?? "" }, set: { identifier in
            guard let key, key == preferenceKey,
                  identifier.isEmpty || candidateIdentifiers.contains(identifier),
                  (settings.voiceIdentifiers[key] ?? "") != identifier else { return }
            if identifier.isEmpty { settings.voiceIdentifiers[key] = nil }
            else { settings.voiceIdentifiers[key] = identifier }
            onSettingsChanged()
        })
    }
    private var missingVoiceMessage: String {
        guard resolvedLanguage != nil else { return "暂时无法确定语言，请先选择原文语言。" }
        let name = isEnglish ? settings.englishAccent.title : languageName
        return "未找到已安装的\(name)声音。请在 macOS 系统设置中下载对应语音后刷新。"
    }
    private func voiceTitle(_ voice: TranslationSpeechVoice) -> String {
        let name = voice.name.isEmpty ? voice.identifier : voice.name
        let quality = voice.quality >= 3 ? " · 高级" : voice.quality >= 2 ? " · 增强" : ""
        return "\(name) · \(voice.language)\(quality)"
    }
    private func saveRateIfNeeded() {
        let rate = settings.normalized.rate
        guard abs(savedRate - rate) >= 0.001 else { return }
        savedRate = rate
        onSettingsChanged()
    }
}
