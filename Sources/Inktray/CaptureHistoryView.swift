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
    @HistoryState private var copyHovered = false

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
            topBar
            controlsBar(matches, hasSelection: selected != nil)
            if let error = history.error {
                HStack(alignment: .top, spacing: 8) {
                    InterfaceIcon(symbol: "warning").foregroundStyle(.orange)
                    Text("截图历史读写失败。\(error)").font(AppStyle.Fonts.compact).textSelection(.enabled)
                    Spacer(minLength: 4)
                }
                .padding(AppStyle.Space.md)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous))
                .padding(.horizontal, AppStyle.Space.xl)
                .padding(.bottom, AppStyle.Space.sm)
            }
            mainPanels(matches: matches, selected: selected)
                .padding(.horizontal, AppStyle.Space.xl)
            footer(selected: selected)
                .padding(.horizontal, AppStyle.Space.xl)
                .padding(.vertical, AppStyle.Space.md)
        }
        .background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .onAppear { history.refresh(); searching = true }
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

    // MARK: - Top Bar & Controls (aligned with TranslationView)

    private var topBar: some View {
        HStack(spacing: AppStyle.Space.xs) {
            Spacer().frame(height: 44)
            if history.enabled && history.entries.contains(where: { $0.text == nil && !$0.recognitionFailed }) {
                ProgressView().controlSize(.small).help("正在识别截图中的文字…")
            }
            IconButton(symbol: "settings", title: "截图历史设置") {
                model.openSettings(.capture)
            }
            Menu {
                Button("截图历史设置") { model.openSettings(.capture) }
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
            .help("更多操作").accessibilityLabel("更多操作")
        }
        .padding(.leading, 84)
        .padding(.trailing, AppStyle.Space.lg)
        .frame(height: 44)
    }

    private func controlsBar(_ items: [CaptureHistoryEntry], hasSelection: Bool) -> some View {
        HStack(spacing: AppStyle.Space.sm) {
            searchField(items)
                .frame(width: 248)
            Button(history.enabled ? "保留 \(history.days) 天 · 仅本机" : "截图历史已关闭") {
                model.openSettings(.capture)
            }
            .buttonStyle(.plain)
            .font(AppStyle.Fonts.compact)
            .foregroundStyle(.secondary)
            .interactivePointer()
            .help("最多保留 \(CaptureHistoryStore.countLimit) 张或 512 MB · 点击前往设置")
            Spacer(minLength: 0)
            if hasSelection {
                SettingsTabs(title: "预览内容", selection: $showingText, options: [
                    SettingsTab(value: false, title: "图片"),
                    SettingsTab(value: true, title: "文字")
                ])
                .frame(width: 128)
            }
        }
        .padding(.horizontal, AppStyle.Space.xl)
        .padding(.top, AppStyle.Space.xs)
        .padding(.bottom, AppStyle.Space.md)
    }

    private func searchField(_ items: [CaptureHistoryEntry]) -> some View {
        HStack(spacing: 6) {
            TextField("搜索截图中的文字", text: $query)
                .textFieldStyle(.plain)
                .font(AppStyle.Fonts.body)
                .focused($searching)
                .onSubmit {
                    selection = items.first?.id
                    searching = false
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    searching = true
                } label: {
                    InterfaceIcon(symbol: "close", size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .interactivePointer()
                .help("清除搜索")
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, AppStyle.Space.md)
        .frame(height: AppStyle.Size.control)
        .background {
            let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
            shape.fill(Color.primary.opacity(0.045))
                .overlay {
                    shape.strokeBorder(
                        searching ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(0.10),
                        lineWidth: searching ? 1.5 : 1
                    )
                }
        }
    }

    // MARK: - Main Panels (aligned with TranslationPanelSurface)

    @ViewBuilder private func mainPanels(matches: [CaptureHistoryEntry], selected: CaptureHistoryEntry?) -> some View {
        if let selected {
            HStack(spacing: AppStyle.Space.md) {
                listPanel(matches, selected: selected.id)
                    .frame(width: 248)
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
                panelTitle(isFiltered ? "匹配结果（\(items.count)）" : "截图列表（\(items.count)）")
                Spacer()
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.horizontal, AppStyle.Space.lg)
            .padding(.top, AppStyle.Space.xs)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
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
        .modifier(HistoryPanelSurface(editable: true))
    }

    private func previewPanel(_ item: CaptureHistoryEntry) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Space.sm) {
                panelTitle("\(item.date.formatted(date: .abbreviated, time: .shortened)) · \(item.width) × \(item.height) px · \(Self.formatBytes(item.bytes))")
                Spacer(minLength: 0)
                IconButton(symbol: "trash", title: "删除这张截图") {
                    confirmation = .one(item.id)
                }
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.leading, AppStyle.Space.lg)
            .padding(.trailing, AppStyle.Space.md)
            .padding(.top, AppStyle.Space.xs)

            if showingText {
                textContent(item)
            } else if let store = history.store {
                CaptureHistoryImage(store: store, id: item.id, thumbnail: false)
                    .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    }
                    .padding(.horizontal, AppStyle.Space.lg)
                    .padding(.top, AppStyle.Space.sm)
                    .padding(.bottom, AppStyle.Space.lg)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("截图预览")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(HistoryPanelSurface(editable: false))
    }

    @ViewBuilder private func textContent(_ entry: CaptureHistoryEntry) -> some View {
        if let text = entry.text, !text.isEmpty {
            ScrollView {
                Text(highlightedText(text))
                    .font(AppStyle.Fonts.reading)
                    .lineSpacing(4)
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
                Text("试试图中的其他文字、多词组合或拼音。").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
                Button("清除搜索") { query = ""; searching = true }
                    .appActionButton()
                    .padding(.top, AppStyle.Space.xs)
            } else if history.enabled {
                Text("暂无截图").font(AppStyle.Fonts.heading)
                Text("复制、保存或贴图后，就能在这里搜索图中文字。").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
            } else {
                Text("截图历史已关闭").font(AppStyle.Fonts.heading)
                Text("开启后，截图和识别文字仅保存在这台 Mac 上。").font(AppStyle.Fonts.body).foregroundStyle(.secondary)
                Button("前往设置") { model.openSettings(.capture) }
                    .appActionButton()
                    .padding(.top, AppStyle.Space.xs)
            }
        }
        .multilineTextAlignment(.center)
        .padding(AppStyle.Space.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(HistoryPanelSurface(editable: false))
    }

    // MARK: - Footer (aligned with TranslationView.footer)

    private func footer(selected: CaptureHistoryEntry?) -> some View {
        let canCopy = selected != nil && (!showingText || selected?.text?.isEmpty == false)
        return HStack(spacing: AppStyle.Space.xs) {
            if let selected {
                toolbarAction("贴图", symbol: "pin") { perform(.pin, selected) }
                    .disabled(model.pinImage == nil || model.mediaActive || model.isCapturing)
                toolbarAction("编辑", symbol: "crop-rotate") { perform(.edit, selected) }
                    .help("在编辑器中继续标注这张截图")
                    .disabled(model.isBusy || model.mediaActive || model.isCapturing)
                if let feedback {
                    Text(feedback)
                        .font(AppStyle.Fonts.compact)
                        .foregroundStyle(.secondary)
                        .padding(.leading, AppStyle.Space.sm)
                }
            } else {
                Text("仅本机 · 最多 \(CaptureHistoryStore.countLimit) 张或 512 MB")
                    .font(AppStyle.Fonts.compact)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: AppStyle.Space.sm)
            Button {
                guard let selected else { return }
                if showingText {
                    feedback = model.copyText(selected.text ?? "") ? "文字已复制" : "写入剪贴板失败"
                } else {
                    perform(.copy, selected)
                }
            } label: {
                HStack(spacing: AppStyle.Space.sm) {
                    Text(showingText ? "复制文字" : "复制图片").font(AppStyle.Fonts.button)
                    Text(verbatim: "⌘↩").font(AppStyle.Fonts.caption).opacity(0.8).accessibilityHidden(true)
                }
            }
            .buttonStyle(HistoryPrimaryCapsuleStyle(hovering: copyHovered))
            .onHover { copyHovered = $0 }
            .interactivePointer()
            .appControlFocus(radius: AppStyle.Size.control / 2)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canCopy)
        }
    }

    private func panelTitle(_ title: String) -> some View {
        Text(verbatim: title)
            .font(AppStyle.Fonts.compact.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }

    private func toolbarAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AppStyle.Space.xs) {
                InterfaceIcon(symbol: symbol)
                Text(verbatim: title).font(AppStyle.Fonts.body).lineLimit(1)
            }
            .padding(.horizontal, AppStyle.Space.sm)
            .frame(height: AppStyle.Size.iconButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle())
        .appControlFocus(radius: AppStyle.Radius.control)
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
                        .frame(width: 58, height: 42)
                        .background(Color.primary.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                        }
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.friendlyDate(entry.date))
                        .font(AppStyle.Fonts.compact.weight(.medium))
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
            .padding(.horizontal, AppStyle.Space.sm)
            .padding(.vertical, 6)
            .background {
                RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.085) : hovering ? Color.primary.opacity(0.04) : .clear)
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

private struct HistoryPrimaryCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .padding(.horizontal, AppStyle.Space.lg)
            .frame(height: AppStyle.Size.iconButton)
            .background {
                if enabled {
                    Capsule().fill(AppStyle.accent)
                        .overlay { Capsule().fill(.black.opacity(configuration.isPressed ? 0.28 : hovering ? 0.18 : 0.12)) }
                } else {
                    Capsule().fill(Color.primary.opacity(0.075))
                }
            }
            .contentShape(Capsule())
    }
}

private struct HistoryPanelSurface: ViewModifier {
    let editable: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous)
        let fill = editable ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.035)
        let outline = Color.primary.opacity(editable ? 0.18 : 0.12)
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(outline, lineWidth: 1).allowsHitTesting(false) }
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
