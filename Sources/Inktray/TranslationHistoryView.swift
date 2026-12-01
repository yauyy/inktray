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
                Text("翻译记录").font(.title3.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).interactivePointer()
            }
            .padding(16)
            if let error = model.translationHistoryError {
                Text("翻译记录读写失败。\(error)")
                    .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.bottom, 12)
            }
            if let selected {
                detail(for: selected)
            } else {
                recordList
            }
        }
        .frame(width: 520, height: 365)
        .onAppear {
            model.loadTranslationHistory()
            searchFocused = true
        }
    }

    private var recordList: some View {
        let matches = model.translationHistory.filter { $0.matches(query) }
        return VStack(alignment: .leading, spacing: 12) {
            TextField("搜索原文或译文", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .padding(.horizontal, 16)
            if matches.isEmpty {
                VStack(spacing: 6) {
                    if model.translationHistoryError == nil {
                        if model.translationHistory.isEmpty {
                            Text("暂无翻译记录").font(.headline)
                            Text("完成一次翻译后，原文和译文会出现在这里。")
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text("没有找到匹配的记录").font(.headline)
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
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                metadata(for: entry)
                                Text(entry.sourceText).lineLimit(1)
                                Text(entry.translatedText).lineLimit(1).foregroundStyle(.secondary)
                            }
                            InterfaceIcon(symbol: "chevron.down", size: 12)
                                .rotationEffect(.degrees(-90)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).interactivePointer()
                }
                .listStyle(.inset)
            }
            Text("仅保存在本机 · 最近 \(TranslationHistoryStore.retentionLimit) 条")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    private func detail(for entry: TranslationHistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("返回列表") { selected = nil }.interactivePointer()
                metadata(for: entry)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    passage("原文", text: entry.sourceText)
                    passage("译文", text: entry.translatedText)
                }
            }
            HStack(spacing: 10) {
                Button("删除这条记录", role: .destructive) {
                    if model.removeTranslationHistoryEntry(entry) { selected = nil }
                }.interactivePointer()
                Spacer()
                Button(copied ? "已复制译文" : "复制译文") {
                    model.copyText(entry.translatedText)
                    copied = true
                }.interactivePointer()
                Button("载入翻译窗口") {
                    model.restoreTranslation(entry)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).interactivePointer()
                .disabled(!model.canRestoreTranslation)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }

    private func metadata(for entry: TranslationHistoryEntry) -> some View {
        HStack {
            Text("\(languageName(entry.sourceLanguage)) → \(languageName(entry.targetLanguage))")
            Spacer(minLength: 8)
            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func passage(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(AppStyle.card, in: RoundedRectangle(cornerRadius: 8))
    }
}
