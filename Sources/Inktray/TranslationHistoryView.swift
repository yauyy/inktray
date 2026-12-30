import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

struct TranslationHistoryView: View {
    @ObservedObject var model: AppModel
    var languageName: (String) -> String

    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool
    @ViewState private var query = ""
    @ViewState private var selected: TranslationHistoryEntry?
    @ViewState private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AppStyle.Space.sm) {
                Text("翻译记录").font(AppStyle.Fonts.heading)
                if !model.translationHistory.isEmpty {
                    Text("\(model.translationHistory.count)")
                        .font(AppStyle.Fonts.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, AppStyle.Space.sm)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
                Button("完成") { dismiss() }
                    .appActionButton()
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, AppStyle.Space.lg)
            .padding(.top, AppStyle.Space.lg)
            .padding(.bottom, AppStyle.Space.md)

            if let error = model.translationHistoryError {
                Text("翻译记录读写失败。\(error)")
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .padding(.horizontal, AppStyle.Space.lg)
                    .padding(.bottom, AppStyle.Space.md)
            }

            if let selected {
                detail(for: selected)
            } else {
                recordList
            }
        }
        .frame(width: 560, height: 416)
        .background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .onAppear {
            model.loadTranslationHistory()
            searchFocused = true
        }
    }

    private var recordList: some View {
        let matches = model.translationHistory.filter { $0.matches(query) }
        return VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            AppSearchField(placeholder: "搜索原文或译文", text: $query, focused: $searchFocused)
                .padding(.horizontal, AppStyle.Space.lg)

            if matches.isEmpty {
                VStack(spacing: AppStyle.Space.sm) {
                    if model.translationHistoryError == nil {
                        if model.translationHistory.isEmpty {
                            Text("暂无翻译记录").font(AppStyle.Fonts.heading)
                            Text("完成一次翻译后，原文和译文会保存在这里。")
                                .font(AppStyle.Fonts.compact)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("没有找到匹配的记录").font(AppStyle.Fonts.heading)
                            Button("清除搜索") { query = ""; searchFocused = true }
                                .appActionButton()
                                .padding(.top, AppStyle.Space.xs)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .appPanelSurface(.recessed)
                .padding(.horizontal, AppStyle.Space.lg)
            } else {
                ScrollView {
                    LazyVStack(spacing: AppStyle.Space.xs) {
                        ForEach(matches) { entry in
                            TranslationHistoryRow(entry: entry, metadata: metadataText(for: entry)) {
                                selected = entry
                                copied = false
                            }
                        }
                    }
                    .padding(AppStyle.Space.sm)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .appPanelSurface(.editable)
                .padding(.horizontal, AppStyle.Space.lg)
            }

            Text("仅保存在本机 · 最多保留 \(TranslationHistoryStore.retentionLimit) 条")
                .font(AppStyle.Fonts.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.bottom, AppStyle.Space.md)
        }
    }

    private func detail(for entry: TranslationHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            HStack(spacing: AppStyle.Space.sm) {
                Button("返回") { selected = nil }
                    .appActionButton()
                Text(metadataText(for: entry))
                    .font(AppStyle.Fonts.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: AppStyle.Space.md) {
                    passage("原文", text: entry.sourceText, role: .editable)
                    passage("译文", text: entry.translatedText, role: .recessed)
                }
            }
            HStack(spacing: AppStyle.Space.sm) {
                Button("删除", role: .destructive) {
                    if model.removeTranslationHistoryEntry(entry) { selected = nil }
                }
                .appActionButton()
                Spacer()
                Button(copied ? "已复制译文" : "复制译文") {
                    if model.copyText(entry.translatedText) { copied = true }
                }
                .appActionButton()
                Button("载入翻译窗口") {
                    model.restoreTranslation(entry)
                    dismiss()
                }
                .appActionButton(prominent: true)
                .disabled(!model.canRestoreTranslation)
            }
        }
        .padding(.horizontal, AppStyle.Space.lg)
        .padding(.bottom, AppStyle.Space.lg)
    }

    private func metadataText(for entry: TranslationHistoryEntry) -> String {
        let date = entry.date.formatted(date: .abbreviated, time: .shortened)
        return "\(languageName(entry.sourceLanguage)) → \(languageName(entry.targetLanguage)) · \(date)"
    }

    private func passage(_ title: String, text: String, role: AppPanelRole) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
            Text(title)
                .font(AppStyle.Fonts.section)
                .foregroundStyle(.secondary)
            Text(text)
                .font(AppStyle.Fonts.reading)
                .lineSpacing(AppStyle.Fonts.readingLineSpacing)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(AppStyle.Space.lg)
        .appPanelSurface(role)
    }
}

private struct TranslationHistoryRow: View {
    let entry: TranslationHistoryEntry
    let metadata: String
    let onSelect: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: AppStyle.Space.md) {
                VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                    Text(metadata)
                        .font(AppStyle.Fonts.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(entry.sourceText)
                        .font(AppStyle.Fonts.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(entry.translatedText)
                        .font(AppStyle.Fonts.compact)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                InterfaceIcon(symbol: "chevron.down", size: AppStyle.Size.iconSmall)
                    .rotationEffect(.degrees(-90))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, AppStyle.Space.md)
            .padding(.vertical, AppStyle.Space.sm)
            .background {
                RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                    .fill(AppStyle.Surface.rowSelection(selected: false, hovered: hovering))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .appControlFocus(radius: AppStyle.Radius.control)
        .interactivePointer()
        .onHover { hovering = $0 }
    }
}
