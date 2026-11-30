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
    private var rateLabel: String { String(format: "%.2f×", settings.normalized.rate) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(paneName)朗读").font(.system(size: 13, weight: .semibold))
                    Text(languageName).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { dismiss() } label: {
                    InterfaceIcon(symbol: "xmark", size: 11).frame(width: 22, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).interactivePointer().accessibilityLabel("关闭朗读选项")
            }
            if isEnglish {
                SettingsTabs(title: "英语口音", selection: accentBinding,
                             options: EnglishSpeechAccent.allCases.map { SettingsTab(value: $0, title: $0.title) })
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("声音").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Button { speech.refreshVoices() } label: {
                        InterfaceIcon(symbol: "arrow.triangle.2.circlepath", size: 13)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }.buttonStyle(.plain).interactivePointer().help("刷新本机已安装的声音").accessibilityLabel("刷新声音列表")
                }
                Picker("朗读声音", selection: voiceBinding) {
                    Text(voices.isEmpty ? "暂无可用声音" : "自动选择").tag("")
                    if selectedVoiceUnavailable {
                        Text("已保存的声音（当前不可用）").tag(selectedIdentifier)
                    }
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voiceTitle(voice)).tag(voice.identifier)
                    }
                }
                .id(preferenceKey)
                .labelsHidden().frame(maxWidth: .infinity)
                .interactivePointer()
                .disabled(preferenceKey == nil || (voices.isEmpty && selectedIdentifier.isEmpty))
                .accessibilityLabel("\(paneName)朗读声音")
                if selectedVoiceUnavailable {
                    Text("所选声音当前不可用，请重新选择或改为自动选择。")
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if voices.isEmpty {
                    Text(missingVoiceMessage)
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("语速").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(rateLabel).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                    Button("恢复 1×") {
                        settings.rate = 1
                        saveRateIfNeeded()
                    }.buttonStyle(.plain).interactivePointer().font(.system(size: 10)).foregroundStyle(AppStyle.accent)
                        .disabled(abs(settings.normalized.rate - 1) < 0.001)
                }
                ControlSlider(value: $settings.rate, range: 0.5...2, step: 0.05, label: "朗读语速", onAdjustmentEnded: saveRateIfNeeded)
                HStack {
                    Text("0.5× · 慢")
                    Spacer()
                    Text("快 · 2×")
                }.font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("语速与口音两侧共用，声音按语言记忆。")
                Text("调整会停止当前朗读，下次播放时生效。")
            }.font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 320)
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
