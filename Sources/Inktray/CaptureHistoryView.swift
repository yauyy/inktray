import AppKit
import SwiftUI

private typealias HistoryState<Value> = SwiftUI.State<Value>

struct CaptureHistoryView: View {
    @ObservedObject private var model: AppModel
    @ObservedObject private var history: CaptureHistory
    @FocusState private var searching: Bool
    @HistoryState private var query = ""
    @HistoryState private var selection: UUID?
    @HistoryState private var showingText = false
    @HistoryState private var confirmation: Deletion?
    @HistoryState private var feedback: String?
    @HistoryState private var actionTask: Task<Void, Never>?

    private enum Deletion: Identifiable {
        case one(UUID), all
        var id: String {
            if case .one(let id) = self { return id.uuidString }
            return "all"
        }
    }

    init(model: AppModel) {
        self.model = model
        history = model.captureHistory
    }

    var body: some View {
        let matches = history.entries.filter { $0.matches(query) }
        let selected = matches.first(where: { $0.id == selection }) ?? matches.first
        VStack(spacing: 0) {
            if let error = history.error {
                Text("截图历史读写失败。\(error)").font(AppStyle.Fonts.compact).foregroundStyle(.red)
                    .textSelection(.enabled).padding(AppStyle.Space.sm)
            }
            HStack(spacing: 0) {
                sidebar(matches, selected: selected?.id)
                    .frame(width: 248)
                Divider()
                if let selected {
                    detail(selected)
                        .id(selected.id)
                } else {
                    emptyState
                }
            }
            Divider()
            HStack {
                Button(history.enabled ? "保留 \(history.days) 天" : "截图历史已关闭") {
                    model.openSettings(.capture)
                }.buttonStyle(.link).interactivePointer().help("前往截图设置")
                Text("仅本机 · 最多 \(CaptureHistoryStore.countLimit) 张或 512 MB").foregroundStyle(.secondary)
                Spacer()
                if history.enabled && history.entries.contains(where: { $0.text == nil && !$0.recognitionFailed }) {
                    Text("正在识别图中文字…").foregroundStyle(.secondary)
                }
                Button("清空历史", role: .destructive) { confirmation = .all }
                    .disabled(history.entries.isEmpty && history.error == nil)
            }
            .font(AppStyle.Fonts.compact)
            .padding(.horizontal, AppStyle.Space.lg).padding(.vertical, AppStyle.Space.sm)
        }
        .background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .onAppear { history.refresh(); searching = true }
        .onChange(of: selected?.id) { actionTask?.cancel(); feedback = nil }
        .onDisappear { actionTask?.cancel() }
        .alert(item: $confirmation) { deletion in
            let title = deletion.id == "all" ? "清空全部截图历史？" : "删除这张历史截图？"
            return Alert(title: Text(title),
                         message: Text("历史中的图片和识别文字将一并删除。已另存的文件和桌面贴图不受影响。"),
                         primaryButton: .destructive(Text("删除")) {
                             switch deletion {
                             case .one(let id): history.remove(id)
                             case .all: history.clear()
                             }
                         }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func sidebar(_ items: [CaptureHistoryEntry], selected: UUID?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Space.xs) {
                TextField("搜索截图中的文字", text: $query)
                    .appFormField(focus: $searching)
                    .onSubmit { selection = items.first?.id; searching = false }
                if !query.isEmpty {
                    Button("清除") { query = ""; searching = true }.buttonStyle(.link).interactivePointer()
                }
            }
            .padding(AppStyle.Space.md)

            List(items, selection: Binding(get: { selected }, set: { selection = $0 })) { item in
                HStack(spacing: AppStyle.Space.sm) {
                    if let store = history.store {
                        CaptureHistoryImage(store: store, id: item.id, thumbnail: true)
                            .frame(width: 68, height: 48)
                            .background(AppStyle.card, in: RoundedRectangle(cornerRadius: AppStyle.Radius.small))
                            .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                        Text(item.date.formatted(date: .abbreviated, time: .shortened))
                            .font(AppStyle.Fonts.compact.weight(.medium)).lineLimit(1)
                        Text(caption(item)).font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, AppStyle.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .tag(item.id)
            }.listStyle(.sidebar)
        }
    }

    private func caption(_ entry: CaptureHistoryEntry) -> String {
        if entry.recognitionFailed { return "文字识别失败" }
        guard let text = entry.text else { return history.enabled ? "正在识别文字…" : "未识别文字" }
        if text.isEmpty { return "\(entry.width) × \(entry.height) px" }
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty, let match = text.localizedStandardRange(of: search) {
            let start = text.index(match.lowerBound, offsetBy: -5, limitedBy: text.startIndex) ?? text.startIndex
            return (start == text.startIndex ? "" : "…") + String(text[start...].prefix(50))
        }
        return String(text.prefix(50))
    }

    private var emptyState: some View {
        VStack(spacing: AppStyle.Space.md) {
            if !history.entries.isEmpty {
                Text("没有找到匹配的截图").font(AppStyle.Fonts.heading)
                Text("试试图中的其他文字或连续数字。").foregroundStyle(.secondary)
            } else if history.enabled {
                Text("暂无截图").font(AppStyle.Fonts.heading)
                Text("复制、保存或贴图后，就能在这里搜索图中文字。").foregroundStyle(.secondary)
            } else {
                Text("截图历史已关闭").font(AppStyle.Fonts.heading)
                Text("开启后，截图和识别文字仅保存在这台 Mac 上。").foregroundStyle(.secondary)
                Button("前往截图设置") { model.openSettings(.capture) }.appActionButton(prominent: true)
            }
        }
        .font(AppStyle.Fonts.body).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppStyle.Space.lg)
    }

    private func detail(_ item: CaptureHistoryEntry) -> some View {
        VStack(spacing: AppStyle.Space.md) {
            HStack {
                Text("\(item.width) × \(item.height) px").font(AppStyle.Fonts.compact)
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                SettingsTabs(title: "预览内容", selection: $showingText, options: [
                    SettingsTab(value: false, title: "图片"),
                    SettingsTab(value: true, title: "文字")
                ]).frame(width: 138)
            }
            if showingText {
                textPreview(item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppStyle.card, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control))
            } else if let store = history.store {
                CaptureHistoryImage(store: store, id: item.id, thumbnail: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("截图预览")
            }
            if let feedback {
                Text(feedback).font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: AppStyle.Space.sm) {
                Button("删除", role: .destructive) { confirmation = .one(item.id) }.appActionButton()
                Spacer()
                Button("贴图") { perform(.pin, item) }.appActionButton()
                    .disabled(model.pinImage == nil || model.mediaActive || model.isCapturing)
                Button("编辑") { perform(.edit, item) }.appActionButton()
                    .help("在编辑器中继续标注这张截图")
                    .disabled(model.isBusy || model.mediaActive || model.isCapturing)
                if showingText {
                    Button("复制文字") {
                        feedback = model.copyText(item.text ?? "") ? "文字已复制" : "写入剪贴板失败"
                    }
                    .appActionButton(prominent: true)
                    .disabled(item.text?.isEmpty != false)
                } else {
                    Button("复制图片") { perform(.copy, item) }.appActionButton(prominent: true)
                }
            }
        }
        .padding(AppStyle.Space.lg)
    }

    @ViewBuilder private func textPreview(_ entry: CaptureHistoryEntry) -> some View {
        if let text = entry.text, !text.isEmpty {
            ScrollView {
                Text(verbatim: text).font(AppStyle.Fonts.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled).padding(AppStyle.Space.md)
            }
        } else if entry.recognitionFailed {
            VStack(spacing: AppStyle.Space.sm) {
                Text("文字识别失败").foregroundStyle(.secondary)
                if history.enabled { Button("重新识别") { history.retry(entry) }.appActionButton() }
            }
        } else {
            Text(entry.text == nil ? (history.enabled ? "正在识别文字…" : "未识别文字") : "未识别到文字")
                .foregroundStyle(.secondary)
        }
    }

    private enum Action { case copy, pin, edit }
    private func perform(_ action: Action, _ item: CaptureHistoryEntry) {
        guard let store = history.store else { return }
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        actionTask?.cancel()
        let copyCount = action == .copy ? NSPasteboard.general.changeCount : nil
        actionTask = Task {
            do {
                if let copyCount {
                    let data = try await Task.detached(priority: .userInitiated) { try store.pngData(item.id) }.value
                    let board = NSPasteboard.general
                    guard !Task.isCancelled, board.changeCount == copyCount,
                          history.entries.contains(where: { $0.id == item.id }) else { return }
                    board.clearContents()
                    feedback = board.setData(data, forType: .png) ? "图片已复制" : "写入剪贴板失败"
                    return
                }
                let image = try await Task.detached(priority: .userInitiated) { try store.image(item.id) }.value
                guard !Task.isCancelled, history.entries.contains(where: { $0.id == item.id }) else { return }
                if action == .edit {
                    guard !model.isBusy, !model.mediaActive, !model.isCapturing else { return }
                    model.setImage(image)
                    model.showWindow?()
                } else {
                    guard !model.mediaActive, !model.isCapturing, let screen else { return }
                    let available = screen.visibleFrame
                    let scale = min(1 / screen.backingScaleFactor, 0.8 * available.width / CGFloat(image.width),
                                    0.8 * available.height / CGFloat(image.height))
                    let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
                    let frame = CGRect(x: available.midX - width / 2, y: available.midY - height / 2,
                                       width: width, height: height)
                    _ = model.pinImage?(image, frame)
                }
            } catch { if !Task.isCancelled { feedback = error.localizedDescription } }
        }
    }
}

private struct CaptureHistoryImage: View {
    let store: CaptureHistoryStore
    let id: UUID
    let thumbnail: Bool
    @HistoryState private var image: CGImage?
    @HistoryState private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed {
                Text("无法读取").font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: id) {
            failed = false
            image = nil
            let loader = Task.detached(priority: .userInitiated) { [store, id, thumbnail] in
                try Task.checkCancellation()
                return try store.image(id, thumbnail: thumbnail, preview: !thumbnail)
            }
            let result = await withTaskCancellationHandler(operation: { await loader.result }, onCancel: { loader.cancel() })
            guard !Task.isCancelled else { return }
            do { image = try result.get() } catch { failed = true }
        }
    }
}
