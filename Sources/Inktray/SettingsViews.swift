import SwiftUI
import AppKit

private typealias SidebarState<Value> = SwiftUI.State<Value>

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用", appearance = "外观", capture = "截图", pin = "贴图", save = "保存", shortcuts = "快捷键", ocr = "文字识别", translation = "翻译引擎", about = "关于"
    var id: String { rawValue }
    var symbol: String { switch self { case .general:"slider.horizontal.3"; case .appearance:"paintpalette"; case .capture:"viewfinder"; case .pin:"pin"; case .save:"square.and.arrow.down"; case .shortcuts:"command.square"; case .ocr:"text.viewfinder"; case .translation:"character.bubble"; case .about:"info.circle" } }
    var detail: String? {
        switch self {
        case .shortcuts: "点击录制框后按下组合键；录制时按 Esc 取消。"
        case .ocr: "截图取字默认复制识别文本，也可在翻译窗口中填入原文。"
        case .translation: "默认使用 macOS 系统翻译，也可连接本机模型服务。"
        default: nil
        }
    }
}

private enum SettingsFormMetrics {
    static let fieldWidth: CGFloat = 352
    static let contentMaxWidth: CGFloat = 640
}

@MainActor final class SettingsSidebar: ObservableObject {
    @Published var visibility: NavigationSplitViewVisibility = .all
}

@MainActor private final class SettingsSidebarAccessory: NSTitlebarAccessoryViewController {
    private let sidebar: SettingsSidebar

    init(sidebar: SettingsSidebar) {
        self.sidebar = sidebar
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .leading
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let host = NSHostingView(rootView: SettingsSidebarToggle(sidebar: sidebar).frame(width: 40, height: 28))
        host.frame.size = host.fittingSize
        view = host
    }
}

private struct SettingsSidebarToggle: View {
    @ObservedObject var sidebar: SettingsSidebar
    @SidebarState private var hovering = false
    private var title: String { sidebar.visibility == .detailOnly ? "显示设置侧栏" : "隐藏设置侧栏" }

    var body: some View {
        Button {
            sidebar.visibility = sidebar.visibility == .detailOnly ? .all : .detailOnly
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14, weight: .regular))
                .frame(width: AppStyle.Size.iconButton, height: 28)
                .contentShape(.interaction, Rectangle())
        }
        .buttonStyle(SettingsSidebarToggleStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .contentShape(.focusEffect, Circle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings-sidebar-toggle")
    }
}

private struct SettingsSidebarToggleStyle: ButtonStyle {
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering || configuration.isPressed ? Color.primary : .secondary)
            .background {
                Circle()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0))
                    .frame(width: 26, height: 26)
            }
    }
}

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var sidebar = SettingsSidebar()

    @MainActor static func install(in window: NSWindow, model: AppModel) {
        let sidebar = SettingsSidebar()
        window.acceptsMouseMovedEvents = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.contentViewController = NSHostingController(rootView: PreferencesView(model: model, sidebar: sidebar))
        // The system sidebar toggle tracks the split separator. Put the button in
        // the window chrome so clicks can keep using the same screen coordinates.
        window.addTitlebarAccessoryViewController(SettingsSidebarAccessory(sidebar: sidebar))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebar.visibility) {
            List(selection: sidebarSelection) {
                Section("应用") {
                    sidebarRow(.general)
                    sidebarRow(.appearance)
                    sidebarRow(.shortcuts)
                }
                Section("截图与输出") {
                    sidebarRow(.capture)
                    sidebarRow(.pin)
                    sidebarRow(.save)
                }
                Section("文字处理") {
                    sidebarRow(.ocr)
                    sidebarRow(.translation)
                }
                Section { sidebarRow(.about) }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 168, ideal: 192, max: 240)
            .toolbar(removing: .sidebarToggle)
            .toolbarVisibility(.hidden, for: .automatic)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: AppStyle.Space.xl) {
                    VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                        Text(model.settingsSection.rawValue)
                            .font(AppStyle.Fonts.title)
                            .accessibilityAddTraits(.isHeader)
                        if let detail = model.settingsSection.detail {
                            Text(detail)
                                .font(AppStyle.Fonts.compact)
                                .foregroundStyle(.secondary)
                        }
                    }
                    // The updater presents its own status, including failures after relaunch.
                    if model.settingsSection != .about {
                        InlineNotice(model: model)
                    }
                    content
                }
                .frame(maxWidth: SettingsFormMetrics.contentMaxWidth, alignment: .leading)
                .padding(AppStyle.Space.page)
                .frame(maxWidth: .infinity)
                .background(SettingsOverlayScroller().accessibilityHidden(true))
            }
            .background(AppStyle.canvas)
            .id(model.settingsSection)
            .toolbarVisibility(.hidden, for: .automatic)
        }
        .tint(AppStyle.accent)
        .environment(\.captureToolbarSkin, model.settings.captureToolbarSkin)
        .modifier(KeyboardFocusPresentation())
    }

    private var sidebarSelection: Binding<SettingsSection?> {
        Binding(get: { model.settingsSection }, set: { section in
            if let section { model.settingsSection = section }
        })
    }

    private func sidebarRow(_ section: SettingsSection) -> some View {
        Label {
            Text(section.rawValue).font(AppStyle.Fonts.body)
        } icon: {
            InterfaceIcon(symbol: section.symbol, size: AppStyle.Size.iconMedium)
                .frame(width: 20)
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityIdentifier("settings-sidebar-row-" + section.rawValue)
        .tag(section)
    }

    @ViewBuilder private var content: some View {
        switch model.settingsSection {
        case .general:
            SettingsGroup(footer: "关闭窗口后，仍可从菜单栏或快捷键随时使用 InkTray。") {
                toggleRow("仅本机处理", detail: "只连接此 Mac 上的模型服务", isOn: $model.settings.localOnly)
                Divider()
                LaunchAtLoginSetting()
            }
            .onChange(of: model.settings.localOnly) { model.saveSettings() }
        case .appearance:
            VStack(alignment: .leading, spacing: AppStyle.Space.xl) {
                SettingsGroup(title: "界面主题") {
                    SettingRow(title: "主题模式") {
                        SettingsTabs(title: "主题模式", selection: $model.settings.appearance, options: [
                            SettingsTab(value: "system", title: "跟随系统"),
                            SettingsTab(value: "light", title: "浅色"),
                            SettingsTab(value: "dark", title: "深色")
                        ])
                    }
                }
                .onChange(of: model.settings.appearance) { model.saveSettings() }
                SettingsGroup(title: "操作栏样式") {
                    ToolbarSkinChoices(selection: savedCaptureSettings.captureToolbarSkin)
                }
            }
        case .capture: captureSettings
        case .pin: pinSettings
        case .save:
            SettingsGroup(footer: "仅在手动保存时写入文件，保存对话框中可随时更改文件名与目录。") {
                SettingRow(title: "默认图片格式") {
                    SettingsTabs(title: "默认图片格式", selection: $model.settings.imageFormat, options: [
                        SettingsTab(value: "png", title: "PNG · 无损"),
                        SettingsTab(value: "jpg", title: "JPEG · 较小")
                    ])
                }
            }
            .onChange(of: model.settings.imageFormat) { model.saveSettings() }
        case .shortcuts: shortcutSettings
        case .ocr: EngineSettingsCard(model: model, config: $model.settings.ocr, key: "ocr")
        case .translation: EngineSettingsCard(model: model, config: $model.settings.translation, key: "translation")
        case .about: AppUpdateSettings(updates: model.updates)
        }
    }

    private var savedCaptureSettings: Binding<UserSettings> {
        Binding(get: { model.settings }, set: { settings in
            model.settings = settings
            model.saveSettings()
        })
    }

    private func toggleRow(_ title: String, detail: String = "", isOn: Binding<Bool>) -> some View {
        SettingRow(title: title, detail: detail) {
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).interactivePointer()
                .accessibilityIdentifier("settings-toggle-" + title)
        }
    }

    private var captureSettings: some View {
        let settings = savedCaptureSettings
        return VStack(alignment: .leading, spacing: AppStyle.Space.xl) {
            SettingsGroup(title: "框选与交互", footer: "Return 复制截图，Esc 退出。「选择」工具下可用方向键微调选区。") {
                toggleRow("自动识别窗口", detail: "悬停预览，单击选中窗口", isOn: settings.captureWindowDetection)
                Divider()
                toggleRow("显示放大镜", detail: "在框选时辅助定位边界", isOn: settings.captureMagnifier)
                Divider()
                toggleRow("复制后结束截图", isOn: settings.copyClosesCapture)
                Divider()
                SettingsDisclosure(title: "选区显示与长截图") {
                    Divider()
                    toggleRow("显示选区信息", detail: "显示坐标、像素尺寸和操作提示", isOn: settings.captureInfo)
                    Divider()
                    toggleRow("显示鼠标光标", detail: "把光标包含在截图中", isOn: settings.captureCursor)
                    Divider()
                    SettingRow(title: "选区颜色") {
                        HStack(spacing: AppStyle.Space.sm) {
                            if model.settings.captureSelectionColor.uppercased() != "#2F80E7" {
                                Button("恢复默认") { settings.captureSelectionColor.wrappedValue = "#2F80E7" }
                                    .appActionButton()
                            }
                            AnchoredColorPicker(title: "选区颜色", hex: settings.captureSelectionColor)
                        }
                    }
                    Divider()
                    SettingRow(title: "长截图默认方向") {
                        SettingsTabs(title: "长截图默认方向", selection: settings.scrollCaptureAxis,
                                     options: ScrollCaptureAxis.allCases.map { SettingsTab(value: $0, title: $0.title) })
                    }
                }
            }

            SettingsGroup(title: "隐私与历史") {
                toggleRow("智能隐私遮挡", detail: "框选后在本机查找手机号、邮箱和身份证号，确认后用实色遮挡。请核对有无遗漏。", isOn: settings.smartPrivacyEnabled)
                Divider()
                toggleRow("截图历史", detail: "在本机保存复制、保存或贴图的截图，并识别图中文字以供搜索。", isOn: settings.captureHistoryEnabled)
                if model.settings.captureHistoryEnabled {
                    Divider()
                    SettingRow(title: "保留时间", detail: "缩短期限会清理过期截图和索引文字") {
                        SettingsTabs(title: "保留时间", selection: settings.captureHistoryDays,
                                     options: [1, 7, 30].map { SettingsTab(value: $0, title: "\($0) 天") })
                    }
                }
                Divider()
                SettingRow(title: "管理截图", detail: "查看、搜索或清空已保存的截图历史") {
                    Button("打开截图历史") { model.showCaptureHistory?() }.appActionButton()
                }
            }

            captureToolbarSettings(settings)
        }
    }

    private func captureToolbarSettings(_ settings: Binding<UserSettings>) -> some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
            SettingsSectionLabel("工具栏与取色")
            SettingsCard {
                toggleRow("显示底部工具栏", detail: "标注、复制、保存、长截图与录制", isOn: settings.captureMainToolbar)
                SettingsDisclosure(title: "自定义底部功能与顺序") {
                    CaptureToolbarEditor(configuration: settings.captureToolbar, axis: .horizontal,
                                         order: \.mainItems, hidden: \.hiddenMainItems,
                                         title: { $0.title }, symbol: { $0.symbol }, hasShapeMenu: { $0 == .shape })
                }
                Divider()
                toggleRow("显示右侧操作栏", detail: "圆角、文字识别、翻译与刷新", isOn: settings.captureSideToolbar)
                SettingsDisclosure(title: "自定义右侧功能与顺序") {
                    CaptureToolbarEditor(configuration: settings.captureToolbar, axis: .vertical,
                                         order: \.sideItems, hidden: \.hiddenSideItems,
                                         title: { $0.title }, symbol: { $0.symbol })
                }
                Divider()
                SettingRow(title: "取色格式", detail: "截图工具栏和菜单栏取色共用") {
                    SettingsTabs(title: "取色格式", selection: settings.colorValueFormat,
                                 options: ColorValueFormat.allCases.map { SettingsTab(value: $0, title: $0.title) })
                }
            }
            HStack(alignment: .center, spacing: AppStyle.Space.md) {
                Text("隐藏的功能仍可从底部工具栏「更多操作」使用。")
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, AppStyle.Space.xs)
                Spacer(minLength: 0)
                Button("恢复两栏默认") {
                    var defaults = model.settings
                    defaults.captureMainToolbar = true
                    defaults.captureSideToolbar = true
                    defaults.captureToolbar = CaptureToolbarConfiguration()
                    settings.wrappedValue = defaults
                }
                .appActionButton()
                .fixedSize()
            }
        }
    }

    private var pinSettings: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.xl) {
            HStack(spacing: AppStyle.Space.xxl) {
                pinPreview(selected: false)
                pinPreview(selected: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, AppStyle.Space.xl)
            .appPanelSurface(.recessed)

            VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
                SettingsSectionLabel("外观样式")
                SettingsCard {
                    toggleRow("显示边框", isOn: $model.settings.pinAppearance.borderEnabled)
                    Divider()
                    toggleRow("窗口阴影", isOn: $model.settings.pinAppearance.shadowEnabled)
                    Divider()
                    SettingRow(title: "选中高亮", detail: "点击贴图后显示") {
                        SettingsTabs(title: "选中高亮", selection: $model.settings.pinAppearance.highlightStyle,
                                     options: PinHighlightStyle.allCases.map { SettingsTab(value: $0, title: $0.title) })
                    }
                    if model.settings.pinAppearance.borderEnabled || model.settings.pinAppearance.highlightStyle != .none {
                        Divider()
                        SettingsDisclosure(title: "自定义边框与高亮") {
                            if model.settings.pinAppearance.borderEnabled {
                                Divider()
                                SettingRow(title: "边框颜色") { AnchoredColorPicker(title: "边框颜色", hex: $model.settings.pinAppearance.borderColor) }
                                Divider()
                                SettingRow(title: "边框宽度") { pinWidth(\.borderWidth, label: "边框宽度") }
                            }
                            if model.settings.pinAppearance.highlightStyle != .none {
                                Divider()
                                SettingRow(title: "高亮颜色") { AnchoredColorPicker(title: "高亮颜色", hex: $model.settings.pinAppearance.highlightColor) }
                                Divider()
                                SettingRow(title: "高亮宽度") { pinWidth(\.highlightWidth, label: "高亮宽度") }
                            }
                        }
                    }
                }
                HStack(alignment: .center, spacing: AppStyle.Space.md) {
                    Text("应用于所有贴图，右键菜单可单独调整单张贴图。")
                        .font(AppStyle.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, AppStyle.Space.xs)
                    Spacer(minLength: 0)
                    Button("恢复默认样式") { model.settings.pinAppearance = PinAppearance() }
                        .appActionButton()
                        .fixedSize()
                }
            }

            SettingsGroup(title: "关闭确认") {
                toggleRow("关闭前确认", detail: "关闭图片贴图或已保存录制预览时询问", isOn: $model.settings.confirmBeforeClosingPins)
                Divider()
                toggleRow("丢弃未保存录制前确认", detail: "关闭未保存的录制时可选择保存或丢弃", isOn: $model.settings.confirmBeforeDiscardingRecording)
            }
            .onChange(of: model.settings.confirmBeforeClosingPins) { model.saveSettings() }
            .onChange(of: model.settings.confirmBeforeDiscardingRecording) { model.saveSettings() }
        }
        .onChange(of: model.settings.pinAppearance) { model.saveSettings() }
    }

    private func pinWidth(_ key: WritableKeyPath<PinAppearance, Double>, label: String) -> some View {
        HStack(spacing: AppStyle.Space.sm) {
            ControlSlider(value: Binding(get: { model.settings.pinAppearance[keyPath: key] },
                                         set: { model.settings.pinAppearance[keyPath: key] = $0 }),
                          range: 1...6, label: label)
                .frame(width: 120)
            Text("\(Int(model.settings.pinAppearance[keyPath: key])) px")
                .font(AppStyle.Fonts.compact.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
        }
    }

    private func pinPreview(selected: Bool) -> some View {
        let appearance = model.settings.pinAppearance
        return VStack(spacing: AppStyle.Space.sm) {
            ZStack {
                Rectangle().fill(AppStyle.Surface.card)
                VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
                    HStack(spacing: AppStyle.Space.sm) {
                        InterfaceIcon(symbol: "viewfinder", size: AppStyle.Size.iconMedium)
                            .foregroundStyle(.secondary)
                        Text("InkTray 贴图")
                            .font(AppStyle.Fonts.compact.weight(.medium))
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.08)).frame(height: 4)
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.08)).frame(width: 64, height: 4)
                }
                .padding(AppStyle.Space.lg)
                PinnedHighlightOverlay(appearance: appearance, selected: selected, includeRegularBorder: true)
            }
            .frame(width: 160, height: 96)
            .shadow(color: appearance.shadowEnabled ? .black.opacity(0.16) : .clear, radius: 8, y: 4)
            Text(selected ? "选中" : "未选中")
                .font(AppStyle.Fonts.caption)
                .foregroundStyle(selected ? .primary : .secondary)
        }
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            SettingsCard {
                ForEach(ShortcutAction.allCases) { action in
                    let hasBinding = model.settings.shortcuts[action.rawValue] != nil
                    SettingRow(title: action.title, detail: action.detail) {
                        HStack(spacing: AppStyle.Space.xs) {
                            ShortcutRecorder(binding: model.settings.shortcuts[action.rawValue],
                                             onRecord: { model.updateShortcut(action, binding: $0) },
                                             onRecording: { model.shortcuts.suspend($0) })
                                .frame(width: 168, height: AppStyle.Size.control)
                            Button { model.updateShortcut(action, binding: nil) } label: {
                                InterfaceIcon(symbol: "xmark.circle", size: AppStyle.Size.iconMedium)
                                    .foregroundStyle(.secondary)
                                    .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(IconButtonStyle())
                            .appControlFocus(radius: AppStyle.Radius.control)
                            .help("清除\(action.title)快捷键")
                            .accessibilityLabel("清除\(action.title)快捷键")
                            .disabled(!hasBinding)
                            .opacity(hasBinding ? 1 : 0)
                        }
                    }
                    if action != ShortcutAction.allCases.last { Divider() }
                }
            }
            if !model.shortcutMessage.isEmpty {
                HStack(spacing: AppStyle.Space.sm) {
                    InterfaceIcon(symbol: model.shortcutFailure ? "exclamationmark.circle" : "checkmark.circle.fill",
                                  size: AppStyle.Size.iconMedium)
                    Text(model.shortcutMessage)
                }
                .font(AppStyle.Fonts.compact)
                .foregroundStyle(model.shortcutFailure ? Color.orange : Color.green)
                .padding(.horizontal, AppStyle.Space.xs)
            } else if !model.hotkeyStatus.isEmpty {
                Text(model.hotkeyStatus)
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppStyle.Space.xs)
            }
            Text("支持 ⌘ / ⌃ / ⌥ 组合键或单独的 F1–F20，仅在通过系统注册后保存。菜单栏入口始终保留。")
                .font(AppStyle.Fonts.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppStyle.Space.xs)
        }
    }
}

/// Uses AppKit's overlay scrollbar for the settings content.
private struct SettingsOverlayScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> Attachment { Attachment() }
    func updateNSView(_ view: Attachment, context: Context) {}

    final class Attachment: NSView {
        private var styleObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            styleObservation = nil
            guard window != nil, let scrollView = enclosingScrollView else { return }
            if !(scrollView.verticalScroller is SettingsScroller) {
                let current = scrollView.verticalScroller
                let scroller = SettingsScroller(frame: current?.frame ?? .zero)
                scroller.controlSize = current?.controlSize ?? .regular
                scrollView.verticalScroller = scroller
            }
            styleObservation = scrollView.observe(\.scrollerStyle, options: .initial) { scrollView, _ in
                guard scrollView.scrollerStyle != .overlay else { return }
                // SwiftUI applies its own style during layout. Update after its setter returns.
                DispatchQueue.main.async { [weak scrollView] in
                    guard let scrollView, scrollView.scrollerStyle != .overlay else { return }
                    scrollView.scrollerStyle = .overlay
                }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private final class SettingsScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}
}

struct SettingsSectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(AppStyle.Fonts.section)
            .foregroundStyle(.secondary)
            .padding(.leading, AppStyle.Space.xs)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
            if let title { SettingsSectionLabel(title) }
            SettingsCard(content: content)
            if let footer {
                Text(footer)
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, AppStyle.Space.xs)
            }
        }
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, AppStyle.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appPanelSurface(.card)
    }
}

struct SettingRow<Content: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing: AppStyle.Space.lg) {
            VStack(alignment: .leading, spacing: AppStyle.Space.xs) {
                Text(title).font(AppStyle.Fonts.body)
                if !detail.isEmpty {
                    Text(detail)
                        .font(AppStyle.Fonts.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            content().layoutPriority(1)
        }
        .padding(.vertical, AppStyle.Space.md)
    }
}

struct EngineSettingsCard: View {
    @ObservedObject var model: AppModel
    @Binding var config: EngineConfig
    let key: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isOCR: Bool { key == "ocr" }
    private var systemMode: EngineMode { isOCR ? .systemOCR : .systemTranslation }
    private var methodTitle: String { isOCR ? "识别方式" : "翻译方式" }
    private var systemTitle: String { isOCR ? "系统识别" : "系统翻译" }
    private var methodDetail: String {
        if isOCR { return config.mode == .systemOCR ? "使用 macOS 在本机识别，无需配置" : "需要支持图像输入的视觉模型" }
        return config.mode == .systemTranslation ? "首次使用时按提示下载语言包，之后可离线翻译" : "连接 LM Studio 等本地模型服务"
    }
    private var loadingModels: Bool { model.modelLoading.contains(key) }
    private var modelIDs: [String] {
        var seen = Set<String>()
        return ([config.model] + (model.modelLists[key] ?? []))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.xl) {
            if config.mode == .remoteAPI {
                SettingsCard {
                    SettingRow(title: "切换引擎", detail: EngineMode.remoteUnavailableMessage) {
                        Button("使用" + systemTitle) {
                            config = EngineConfig(mode: systemMode, instruction: config.instruction)
                        }.appActionButton()
                    }
                }
            } else {
                SettingsCard {
                    SettingRow(title: methodTitle, detail: methodDetail) {
                        SettingsTabs(title: methodTitle, selection: $config.mode, options: [
                            SettingsTab(value: systemMode, title: systemTitle),
                            SettingsTab(value: .localService, title: "本地模型")
                        ])
                    }
                }
            }
            if config.mode == .localService {
                serviceSettings.transition(.opacity)
            }
            HStack(spacing: AppStyle.Space.sm) {
                if model.status == "设置已保存" {
                    HStack(spacing: AppStyle.Space.xs) {
                        InterfaceIcon(symbol: "checkmark.circle.fill", size: AppStyle.Size.iconMedium)
                            .foregroundStyle(.green)
                        Text("设置已保存")
                            .font(AppStyle.Fonts.compact)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, AppStyle.Space.xs)
                }
                Spacer()
                Button("保存设置") { model.saveSettings() }
                    .appActionButton(prominent: true)
                    .accessibilityIdentifier("settings-save-engine")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: config.mode)
    }

    private var serviceSettings: some View {
        SettingsGroup(title: "本地服务配置") {
            SettingRow(title: "服务地址") {
                TextField("http://127.0.0.1:1234/v1", text: $config.baseURL)
                    .appFormField()
                    .frame(maxWidth: SettingsFormMetrics.fieldWidth)
                    .accessibilityLabel("服务地址")
                    .accessibilityIdentifier("settings-service-address")
            }
            Divider()
            SettingRow(title: "模型") {
                HStack(spacing: AppStyle.Space.sm) {
                    let placeholder = modelIDs.isEmpty ? "读取后选择模型" : "选择模型"
                    AppChoiceMenu(title: "模型列表", value: config.model.isEmpty ? placeholder : config.model) {
                        Picker("模型列表", selection: $config.model) {
                            Text("选择模型").tag("")
                            ForEach(modelIDs, id: \.self) { Text(verbatim: $0).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .disabled(modelIDs.isEmpty)
                    .accessibilityIdentifier("settings-model-list")
                    Button { model.loadModels(for: key) } label: {
                        HStack(spacing: AppStyle.Space.xs) {
                            if loadingModels { ProgressView().controlSize(.small).accessibilityHidden(true) }
                            Text(loadingModels ? "读取中" : "读取模型")
                        }
                    }
                    .appActionButton()
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(loadingModels)
                    .accessibilityLabel(loadingModels ? "正在读取模型" : "读取模型")
                    .accessibilityIdentifier("settings-fetch-models")
                }
                .frame(maxWidth: SettingsFormMetrics.fieldWidth)
            }
            if let state = model.probeStatus[key], !state.isEmpty {
                let isSuccess = state.hasPrefix("已连接")
                Text(state)
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(isSuccess ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, AppStyle.Space.md)
            } else if modelIDs.isEmpty {
                Text("使用 LM Studio 时，先在 Developer 页面启动服务，再点「读取模型」。")
                    .font(AppStyle.Fonts.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, AppStyle.Space.md)
            }
            Divider()
            SettingsDisclosure(title: "手动填写模型 ID 与自定义指令") {
                SettingRow(title: "模型 ID") {
                    TextField("模型 ID", text: $config.model)
                        .appFormField()
                        .frame(maxWidth: SettingsFormMetrics.fieldWidth)
                        .accessibilityLabel("模型 ID")
                        .accessibilityIdentifier("settings-model-id")
                }
                Divider()
                SettingRow(title: "自定义指令", detail: isOCR ? "" : "使用 {source} 和 {target} 代表源语言与目标语言。") {
                    TextField("留空使用内置指令", text: $config.instruction, axis: .vertical)
                        .lineLimit(3...5)
                        .appFormField(multiline: true)
                        .frame(maxWidth: SettingsFormMetrics.fieldWidth)
                        .accessibilityLabel("自定义指令")
                        .accessibilityIdentifier("settings-engine-instruction")
                }
            }
        }
    }
}
