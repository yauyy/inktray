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
            HStack {
                Text("翻译记录").font(AppStyle.Fonts.heading)
                Spacer()
                Button("完成") { dismiss() }.appActionButton().keyboardShortcut(.cancelAction)
            }
            .padding(AppStyle.Space.lg)
            if let error = model.translationHistoryError {
                Text("翻译记录读写失败。\(error)")
                    .font(AppStyle.Fonts.caption).foregroundStyle(.red).textSelection(.enabled)
                    .padding(.horizontal, AppStyle.Space.lg).padding(.bottom, AppStyle.Space.md)
            }
            if let selected {
                detail(for: selected)
            } else {
                recordList
            }
        }
        .frame(width: 520, height: 365)
        .modifier(KeyboardFocusPresentation())
        .onAppear {
            model.loadTranslationHistory()
            searchFocused = true
        }
    }

    private var recordList: some View {
        let matches = model.translationHistory.filter { $0.matches(query) }
        return VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            TextField("搜索原文或译文", text: $query)
                .appFormField(focus: $searchFocused)
                .padding(.horizontal, AppStyle.Space.lg)
            if matches.isEmpty {
                VStack(spacing: AppStyle.Space.sm) {
                    if model.translationHistoryError == nil {
                        if model.translationHistory.isEmpty {
                            Text("暂无翻译记录").font(AppStyle.Fonts.heading)
                            Text("完成一次翻译后，原文和译文会出现在这里。")
                                .font(AppStyle.Fonts.body).foregroundStyle(.secondary)
                        } else {
                            Text("没有找到匹配的记录").font(AppStyle.Fonts.heading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(matches) { entry in
                    Button {
                        selected = entry
                        copied = false
                    } label: {
                        HStack(spacing: AppStyle.Space.md) {
                            VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                                metadata(for: entry)
                                Text(entry.sourceText).font(AppStyle.Fonts.body).lineLimit(1)
                                Text(entry.translatedText).font(AppStyle.Fonts.body).lineLimit(1).foregroundStyle(.secondary)
                            }
                            InterfaceIcon(symbol: "chevron.down", size: 12)
                                .rotationEffect(.degrees(-90)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, AppStyle.Space.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).appControlFocus(radius: AppStyle.Radius.control).interactivePointer()
                }
                .listStyle(.inset)
            }
            Text("仅保存在本机 · 最近 \(TranslationHistoryStore.retentionLimit) 条")
                .font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                .padding(.horizontal, AppStyle.Space.lg).padding(.bottom, AppStyle.Space.md)
        }
    }

    private func detail(for entry: TranslationHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            HStack {
                Button("返回列表") { selected = nil }.appActionButton()
                metadata(for: entry)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: AppStyle.Space.lg) {
                    passage("原文", text: entry.sourceText)
                    passage("译文", text: entry.translatedText)
                }
            }
            HStack(spacing: AppStyle.Space.sm) {
                Button("删除这条记录", role: .destructive) {
                    if model.removeTranslationHistoryEntry(entry) { selected = nil }
                }.appActionButton()
                Spacer()
                Button(copied ? "已复制译文" : "复制译文") {
                    model.copyText(entry.translatedText)
                    copied = true
                }.appActionButton()
                Button("载入翻译窗口") {
                    model.restoreTranslation(entry)
                    dismiss()
                }
                .appActionButton(prominent: true)
                .disabled(!model.canRestoreTranslation)
            }
        }
        .padding(.horizontal, AppStyle.Space.lg).padding(.bottom, AppStyle.Space.lg)
    }

    private func metadata(for entry: TranslationHistoryEntry) -> some View {
        HStack {
            Text("\(languageName(entry.sourceLanguage)) → \(languageName(entry.targetLanguage))")
            Spacer(minLength: AppStyle.Space.sm)
            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
        }
        .font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func passage(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
            Text(title).font(AppStyle.Fonts.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(text).font(AppStyle.Fonts.reading).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(AppStyle.Space.md)
        .background(AppStyle.card, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
    }
}
