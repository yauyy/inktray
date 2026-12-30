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

    @MainActor static func install(in window: NSWindow, model: AppModel) {
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: CaptureHistoryView(model: model).tint(AppStyle.accent).ignoresSafeArea())
    }

    var body: some View {
        let matches = history.search(query)
        let selected = matches.first(where: { $0.id == selection }) ?? matches.first
        VStack(spacing: 0) {
            topBar(matches, hasSelection: selected != nil)
            if let error = history.error {
                HStack(alignment: .top, spacing: AppStyle.Space.sm) {
                    InterfaceIcon(symbol: "warning", size: AppStyle.Size.iconMedium).foregroundStyle(.orange)
                    Text("截图历史读写失败。\(error)").font(AppStyle.Fonts.compact).textSelection(.enabled)
                    Spacer(minLength: AppStyle.Space.xs)
                }
                .padding(AppStyle.Space.md)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.bottom, AppStyle.Space.sm)
            }
            mainPanels(matches: matches, selected: selected)
                .padding(.horizontal, AppStyle.Space.lg)
            footer(selected: selected)
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.vertical, AppStyle.Space.md)
        }
        .background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .onAppear { history.refresh() }
        .onChange(of: selected?.id) { actionTask?.cancel(); feedback = nil }
        .onDisappear { actionTask?.cancel() }
        .background {
            Button("") { searching = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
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

    // MARK: - Unified Top Bar

    private func topBar(_ items: [CaptureHistoryEntry], hasSelection: Bool) -> some View {
        let retentionTitle = history.enabled ? "历史设置（保留 \(history.days) 天 · 仅本机）" : "历史设置（已关闭）"
        return HStack(spacing: AppStyle.Space.sm) {
            AppSearchField(placeholder: "搜索截图中的文字", text: $query, focused: $searching) {
                selection = items.first?.id
                searching = false
            }
            .frame(width: 240)

            Spacer(minLength: AppStyle.Space.md)

            if history.enabled && history.entries.contains(where: { $0.text == nil && !$0.recognitionFailed }) {
                ProgressView()
                    .controlSize(.small)
                    .help("正在识别截图中的文字…")
            }

            if hasSelection {
                SettingsTabs(title: "预览内容", selection: $showingText, options: [
                    SettingsTab(value: false, title: "图片"),
                    SettingsTab(value: true, title: "文字")
                ])
                .frame(width: 128)
            }

            Menu {
                Button(retentionTitle) { model.openSettings(.capture) }
                Divider()
                Button("清空全部历史", role: .destructive) { confirmation = .all }
                    .disabled(history.entries.isEmpty && history.error == nil)
            } label: {
                InterfaceIcon(symbol: "ellipsis")
                    .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .appControlFocus(radius: AppStyle.Radius.control)
            .modifier(IconHoverBackground())
            .help("更多操作")
            .accessibilityLabel("更多操作")
        }
        .padding(.leading, 80)
        .padding(.trailing, AppStyle.Space.lg)
        .frame(height: AppStyle.Size.header)
        .padding(.bottom, AppStyle.Space.sm)
    }

    // MARK: - Main Panels

    @ViewBuilder private func mainPanels(matches: [CaptureHistoryEntry], selected: CaptureHistoryEntry?) -> some View {
        if let selected {
            HStack(spacing: AppStyle.Space.md) {
                listPanel(matches, selected: selected.id)
                    .frame(width: 240)
                previewPanel(selected)
                    .id(selected.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyPanel
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func listPanel(_ items: [CaptureHistoryEntry], selected: UUID) -> some View {
        let isFiltered = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 0) {
            HStack {
                Text(isFiltered ? "匹配 \(items.count) 张" : "\(items.count) 张截图")
                    .font(AppStyle.Fonts.section.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.horizontal, AppStyle.Space.lg)
            .padding(.top, AppStyle.Space.xs)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: AppStyle.Space.xs) {
                        ForEach(items) { item in
                            CaptureHistoryRow(
                                entry: item,
                                store: history.store,
                                isSelected: item.id == selected,
                                snippet: highlightedSnippet(for: item)
                            ) {
                                selection = item.id
                                searching = false
                            }
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, AppStyle.Space.sm)
                    .padding(.bottom, AppStyle.Space.sm)
                }
                .onKeyPress(.upArrow) {
                    stepSelection(-1, in: items, current: selected, proxy: proxy)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    stepSelection(1, in: items, current: selected, proxy: proxy)
                    return .handled
                }
            }
        }
        .frame(maxHeight: .infinity)
        .appPanelSurface(.editable)
    }

    private func previewPanel(_ item: CaptureHistoryEntry) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Space.sm) {
                Text("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(item.width) × \(item.height) px · \(Self.formatBytes(item.bytes))")
                    .font(AppStyle.Fonts.compact.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                IconButton(symbol: "trash", title: "删除这张截图") {
                    confirmation = .one(item.id)
                }
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.leading, AppStyle.Space.lg)
            .padding(.trailing, AppStyle.Space.sm)
            .padding(.top, AppStyle.Space.xs)

            if showingText {
                textContent(item)
            } else if let store = history.store {
                CaptureHistoryImage(store: store, id: item.id, thumbnail: false)
                    .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                            .strokeBorder(AppStyle.Border.subtle(), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                    .padding(.horizontal, AppStyle.Space.lg)
                    .padding(.top, AppStyle.Space.sm)
                    .padding(.bottom, AppStyle.Space.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("截图预览")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .appPanelSurface(.recessed)
    }

    @ViewBuilder private func textContent(_ entry: CaptureHistoryEntry) -> some View {
        if let text = entry.text, !text.isEmpty {
            ScrollView {
                Text(highlightedText(text))
                    .font(AppStyle.Fonts.reading)
                    .lineSpacing(AppStyle.Fonts.readingLineSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, AppStyle.Space.lg)
                    .padding(.vertical, AppStyle.Space.sm)
            }
        } else if entry.recognitionFailed {
            VStack(spacing: AppStyle.Space.sm) {
                Text("文字识别失败").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
                if history.enabled { Button("重新识别") { history.retry(entry) }.appActionButton() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(entry.text == nil ? (history.enabled ? "正在识别图中文字…" : "未识别文字") : "未识别到文字")
                .font(AppStyle.Fonts.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyPanel: some View {
        let isSearchingEmpty = !history.entries.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: AppStyle.Space.sm) {
            if isSearchingEmpty {
                Text("没有找到匹配的截图").font(AppStyle.Fonts.heading)
                Text("试试图中的其他文字、多词组合或拼音。")
                    .font(AppStyle.Fonts.compact)
                    .foregroundStyle(.secondary)
                Button("清除搜索") { query = ""; searching = true }
                    .appActionButton()
                    .padding(.top, AppStyle.Space.xs)
            } else if history.enabled {
                Text("暂无截图").font(AppStyle.Fonts.heading)
                Text("复制、保存或贴图后，即可在这里按图中文字快速检索。")
                    .font(AppStyle.Fonts.compact)
                    .foregroundStyle(.secondary)
            } else {
                Text("截图历史已关闭").font(AppStyle.Fonts.heading)
                Text("开启后，截图和识别文字仅保存在这台 Mac 上。")
                    .font(AppStyle.Fonts.compact)
                    .foregroundStyle(.secondary)
                Button("前往设置") { model.openSettings(.capture) }
                    .appActionButton()
                    .padding(.top, AppStyle.Space.xs)
            }
        }
        .multilineTextAlignment(.center)
        .padding(AppStyle.Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appPanelSurface(.recessed)
    }

    // MARK: - Footer

    private func footer(selected: CaptureHistoryEntry?) -> some View {
        let canCopy = selected != nil && (!showingText || selected?.text?.isEmpty == false)
        return HStack(spacing: AppStyle.Space.sm) {
            if let selected {
                AppToolbarActionButton(title: "贴图", symbol: "pin") { perform(.pin, selected) }
                    .disabled(model.pinImage == nil || model.mediaActive || model.isCapturing)
                AppToolbarActionButton(title: "编辑", symbol: "crop-rotate") { perform(.edit, selected) }
                    .help("在编辑器中继续标注这张截图")
                    .disabled(model.isBusy || model.mediaActive || model.isCapturing)
                if let feedback {
                    Text(feedback)
                        .font(AppStyle.Fonts.compact)
                        .foregroundStyle(.secondary)
                        .padding(.leading, AppStyle.Space.xs)
                }
                Spacer(minLength: AppStyle.Space.sm)
                AppPrimaryCapsuleButton(title: showingText ? "复制文字" : "复制图片", shortcutHint: "⌘↩") {
                    if showingText {
                        feedback = model.copyText(selected.text ?? "") ? "文字已复制" : "写入剪贴板失败"
                    } else {
                        perform(.copy, selected)
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canCopy)
            } else {
                Text(history.enabled
                     ? "仅保存在本机 · 保留 \(history.days) 天，最多 \(CaptureHistoryStore.countLimit) 张或 512 MB"
                     : "仅保存在本机 · 最多 \(CaptureHistoryStore.countLimit) 张或 512 MB")
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: AppStyle.Size.control)
    }

    private func stepSelection(_ delta: Int, in items: [CaptureHistoryEntry], current: UUID, proxy: ScrollViewProxy) {
        guard !items.isEmpty else { return }
        let index = items.firstIndex(where: { $0.id == current }) ?? 0
        let next = items[min(max(0, index + delta), items.count - 1)].id
        selection = next
        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(next) }
    }

    // MARK: - Snippet & Highlighting

    private func queryTerms() -> [String] {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    private func highlightedSnippet(for entry: CaptureHistoryEntry) -> AttributedString {
        if entry.recognitionFailed { return AttributedString("文字识别失败") }
        guard let text = entry.text else {
            return AttributedString(history.enabled ? "正在识别文字…" : "未识别文字")
        }
        let condensed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if condensed.isEmpty { return AttributedString("\(entry.width) × \(entry.height) px") }
        let terms = queryTerms()
        var snippet = String(condensed.prefix(56))
        if let firstHit = terms.compactMap({ condensed.localizedStandardRange(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            let start = condensed.index(firstHit.lowerBound, offsetBy: -8, limitedBy: condensed.startIndex) ?? condensed.startIndex
            snippet = (start == condensed.startIndex ? "" : "…") + String(condensed[start...].prefix(56))
        }
        return highlight(snippet, terms: terms)
    }

    private func highlightedText(_ text: String) -> AttributedString {
        highlight(text, terms: queryTerms())
    }

    private func highlight(_ text: String, terms: [String]) -> AttributedString {
        var attributed = AttributedString(text)
        guard !terms.isEmpty else { return attributed }
        for term in terms where !term.isEmpty {
            var searchStart = attributed.startIndex
            while searchStart < attributed.endIndex,
                  let range = attributed[searchStart..<attributed.endIndex].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                attributed[range].foregroundColor = AppStyle.accent
                searchStart = range.upperBound
            }
        }
        return attributed
    }

    private static func formatBytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }

    // MARK: - Actions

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

private struct CaptureHistoryRow: View {
    let entry: CaptureHistoryEntry
    let store: CaptureHistoryStore?
    let isSelected: Bool
    let snippet: AttributedString
    let onSelect: () -> Void
    @HistoryState private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: AppStyle.Space.sm) {
                if let store {
                    CaptureHistoryImage(store: store, id: entry.id, thumbnail: true)
                        .frame(width: 56, height: 40)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous)
                                .strokeBorder(AppStyle.Border.subtle(), lineWidth: 1)
                        }
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                    Text(Self.friendlyDate(entry.date))
                        .font(AppStyle.Fonts.compact.weight(isSelected ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(snippet)
                        .font(AppStyle.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(AppStyle.Space.sm)
            .background {
                let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                shape.fill(AppStyle.Surface.rowSelection(selected: isSelected, hovered: hovering))
                    .overlay {
                        if isSelected {
                            shape.strokeBorder(AppStyle.accent.opacity(0.28), lineWidth: 1)
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .interactivePointer()
        .onHover { hovering = $0 }
    }

    private static func friendlyDate(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "今天 \(time)" }
        if calendar.isDateInYesterday(date) { return "昨天 \(time)" }
        return date.formatted(.dateTime.month().day().hour().minute())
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
