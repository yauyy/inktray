import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

/// Reading controls stay inside each text card, alongside any word pronunciation.
struct TranslationReadingFooter: View {
    @ObservedObject var speech: TranslationSpeechController
    @Binding var settings: TranslationSpeechSettings
    let text: String
    let language: String
    let target: TranslationSpeechTarget
    var onClear: (() -> Void)? = nil
    var onSettingsChanged: () -> Void = {}
    @ViewState private var pronunciation: WordPronunciation?
    @ViewState private var resolvedQuery: PronunciationQuery?
    @ViewState private var showingOptions = false
    @ViewState private var slowPlayback = false

    private struct PronunciationQuery: Equatable {
        let text: String
        let language: String
    }
    private var query: PronunciationQuery { PronunciationQuery(text: text, language: language) }
    private var isWord: Bool { WordPronunciationProvider.isSingleWord(text, language: language) }
    private var pending: Bool { isWord && resolvedQuery != query }
    private var visiblePronunciation: WordPronunciation? { resolvedQuery == query ? pronunciation : nil }
    private var isReading: Bool { speech.activeTarget == target }
    private var paneName: String { target == .source ? "原文" : "译文" }
    private var voiceLanguage: String { language == "auto" ? visiblePronunciation?.language ?? language : language }
    private var readings: [TranslationPronunciationReading] {
        visiblePronunciation.map(TranslationPronunciationParser.readings) ?? []
    }
    private var activeReadingIdentifier: String? {
        guard isReading, !slowPlayback else { return nil }
        return readings.first { reading in
            reading.accent == nil || reading.accent?.languageCode == speech.activeVoicePreferenceKey
        }?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
            readingControls
            if let guide = visiblePronunciation?.guide {
                HStack(spacing: AppStyle.Space.md) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppStyle.Space.lg) { guideLabels(guide) }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: AppStyle.Space.xs) { guideLabels(guide) }
                    }
                    .font(AppStyle.Fonts.body)
                    .fixedSize(horizontal: false, vertical: true)
                    Button {
                        if isReading && slowPlayback { speech.stop(); return }
                        if isReading { speech.stop() }
                        slowPlayback = true
                        speech.toggle(text: text, language: "en", target: target, settings: settings.slowAmerican)
                    } label: {
                        Text(isReading && slowPlayback ? "停止" : "慢读")
                            .font(AppStyle.Fonts.compact.weight(.medium)).foregroundStyle(AppStyle.accent)
                            .padding(AppStyle.Space.xs).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).interactivePointer()
                    .appControlFocus(radius: AppStyle.Radius.small)
                    .fixedSize()
                    .accessibilityLabel(isReading && slowPlayback ? "停止慢读" : "慢速朗读\(paneName)美音")
                }
            }
        }
        .padding(.horizontal, AppStyle.Space.lg).padding(.bottom, AppStyle.Space.sm)
        .onDisappear { showingOptions = false }
        .task(id: query) {
            let request = query
            // Chinese dictionary headwords can contain several tokenizer units.
            // The provider validates exact headwords before returning a reading.
            guard WordPronunciationProvider.normalizedTerm(request.text) != nil else {
                pronunciation = nil; resolvedQuery = request; return
            }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let result = await WordPronunciationProvider.shared.lookup(text: request.text, language: request.language)
            guard !Task.isCancelled else { return }
            pronunciation = result; resolvedQuery = request
        }
    }

    @ViewBuilder private func guideLabels(_ guide: EnglishReadingGuide) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Space.sm) {
            Text("美音拼读").font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize()
            // Give narrow panes a line break between syllables, including all-caps stress.
            Text(guide.english.replacingOccurrences(of: "·", with: "·\u{200B}")).fontWeight(.medium)
                .accessibilityLabel(guide.english)
        }
        .help("按音节拼读，大写部分重读")
        HStack(alignment: .firstTextBaseline, spacing: AppStyle.Space.sm) {
            Text("近似音").font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize()
            Text(approximation(guide))
                .accessibilityLabel(guide.chinese)
        }
        .help("每个圆点分隔一个音节。粗体重读，小字轻带过，不单独读成一拍。中文近似音仅供参考，请配合慢读。")
    }

    private func approximation(_ guide: EnglishReadingGuide) -> AttributedString {
        func cue(_ text: String) -> AttributedString {
            var value = AttributedString(text)
            value.font = AppStyle.Fonts.caption
            value.foregroundColor = .secondary
            return value
        }
        var result = AttributedString()
        for syllable in guide.syllables {
            if !result.characters.isEmpty { result += AttributedString("·") }
            var core = AttributedString(syllable.core)
            if syllable.stressed { core.font = AppStyle.Fonts.body.weight(.bold) }
            result += cue(syllable.leading) + core + cue(syllable.trailing)
        }
        return result
    }

    private var readingControls: some View {
        HStack(alignment: .center, spacing: AppStyle.Space.sm) {
            if !readings.isEmpty {
                HStack(alignment: .top, spacing: AppStyle.Space.xs) {
                    TranslationPronunciationChips(readings: readings, activeIdentifier: activeReadingIdentifier,
                                                  paneName: paneName, onRead: readPronunciation)
                    if isReading && !slowPlayback && activeReadingIdentifier == nil { playbackButton }
                    optionsButton
                }
                .layoutPriority(1)
                Spacer(minLength: AppStyle.Space.xs)
            } else {
                if isWord {
                    Text(pending ? "查询读音…" : "暂无本地读音")
                        .font(AppStyle.Fonts.caption).foregroundStyle(.tertiary)
                }
                Spacer(minLength: AppStyle.Space.xs)
                HStack(spacing: 0) {
                    playbackButton
                    optionsButton
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            if let onClear {
                IconButton(symbol: "trash", title: "清空原文", action: onClear)
            }
        }
    }

    private var playbackButton: some View {
        Button {
            slowPlayback = false
            speech.toggle(text: text, language: voiceLanguage, target: target, settings: settings)
        } label: {
            InterfaceIcon(symbol: isReading ? "stop.fill" : "speaker.wave.2", size: AppStyle.Size.icon)
                .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle(selected: isReading))
        .appControlFocus(radius: AppStyle.Radius.control)
        .help(isReading ? "停止朗读\(paneName)" : "朗读\(paneName)")
        .accessibilityLabel(isReading ? "停止朗读\(paneName)" : "朗读\(paneName)")
        .accessibilityValue(isReading ? "正在朗读" : "")
        .disabled((pending && !isReading) || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    private var optionsButton: some View {
        Button { showingOptions.toggle() } label: {
            InterfaceIcon(symbol: "chevron.down", size: 12)
                .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle(selected: showingOptions))
        .appControlFocus(radius: AppStyle.Radius.control)
        .help("声音、语速与英语口音")
        .accessibilityLabel("\(paneName)朗读选项")
        .popover(isPresented: $showingOptions, arrowEdge: .bottom) {
            TranslationSpeechOptions(speech: speech, settings: $settings, text: text, language: voiceLanguage,
                                     paneName: paneName, onSettingsChanged: onSettingsChanged)
        }
    }
    private func readPronunciation(_ reading: TranslationPronunciationReading) {
        if isReading {
            if activeReadingIdentifier == reading.id { speech.stop(); return }
            speech.stop()
        }
        slowPlayback = false
        var playbackSettings = settings
        if let accent = reading.accent { playbackSettings.englishAccent = accent }
        speech.toggle(text: text, language: voiceLanguage, target: target, settings: playbackSettings)
    }
}

struct TranslationSpeechNotice: View {
    @ObservedObject var speech: TranslationSpeechController
    var body: some View {
        if let error = speech.error {
            HStack(alignment: .center, spacing: AppStyle.Space.sm) {
                Text(error).font(AppStyle.Fonts.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer(minLength: AppStyle.Space.xs)
                IconButton(symbol: "xmark", title: "关闭朗读提示") { speech.clearError() }
            }
            .padding(.horizontal, AppStyle.Space.md).padding(.vertical, AppStyle.Space.xs)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
            .padding(.bottom, AppStyle.Space.sm)
        }
    }
}
