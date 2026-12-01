import SwiftUI
import AppKit

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用", appearance = "外观", capture = "截图", pin = "贴图", save = "保存", shortcuts = "快捷键 / 动作", ocr = "文字识别", translation = "翻译引擎", about = "关于"
    var id: String { rawValue }
    var symbol: String { switch self { case .general:"slider.horizontal.3"; case .appearance:"paintpalette"; case .capture:"viewfinder"; case .pin:"pin"; case .save:"square.and.arrow.down"; case .shortcuts:"command.square"; case .ocr:"text.viewfinder"; case .translation:"character.bubble"; case .about:"info.circle" } }
    var detail: String { switch self { case .general:"处理位置与桌面行为"; case .appearance:"让映译融入你的桌面"; case .capture:"设置框选和截图时的显示方式"; case .pin:"边框、阴影与点选时的高亮样式"; case .save:"图片导出与剪贴板"; case .shortcuts:"点击快捷键框，直接按下想使用的组合键"; case .ocr:"独立配置截图取字使用的引擎"; case .translation:"连接 LM Studio 等本地模型服务"; case .about:"截图、标注、取字与翻译" } }
}
struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:9) { Image(nsImage:NSImage(named:NSImage.applicationIconName) ?? NSImage()).resizable().frame(width:34,height:34); Text("映译设置").font(.system(size:15,weight:.semibold)) }.padding(.horizontal,11).padding(.top,23).padding(.bottom,22)
                ForEach(SettingsSection.allCases) { section in
                    Button { model.settingsSection = section } label: {
                        HStack(spacing:12) { InterfaceIcon(symbol:section.symbol).font(.system(size:17)).frame(width:22); Text(section.rawValue).font(.system(size:13,weight:model.settingsSection == section ? .medium : .regular)); Spacer() }
                            .padding(.horizontal,13).frame(maxWidth:.infinity,minHeight:41,maxHeight:41)
                            .contentShape(Rectangle())
                            .foregroundStyle(model.settingsSection == section ? .white : Color.primary.opacity(0.8)).background(model.settingsSection == section ? AppStyle.accent : .clear,in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain).interactivePointer()
                }
                Spacer()
            }.padding(.horizontal,12).frame(width:184).background(AppStyle.card)
            Rectangle().fill(Color.primary.opacity(0.055)).frame(width:1)
            VStack(alignment:.leading,spacing:0) {
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:8) { Text(model.settingsSection.rawValue).font(.system(size:25,weight:.semibold)); Text(model.settingsSection.detail).font(.system(size:12)).foregroundStyle(.secondary) }; Spacer()
                }.padding(.horizontal,30).padding(.top,29).padding(.bottom,24)
                ScrollView {
                    VStack(alignment:.leading,spacing:18) {
                        InlineNotice(model:model)
                        content
                            .id(model.settingsSection)
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
                    }
                    .padding(.horizontal,30).padding(.bottom,28)
                    .background(SettingsOverlayScroller().accessibilityHidden(true))
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(nsColor:.windowBackgroundColor))
        }.tint(AppStyle.accent)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.settingsSection)
    }
    @ViewBuilder private var content: some View {
        switch model.settingsSection {
        case .general:
            SettingsCard {
                SettingRow(title:"仅本机处理",detail:"开启后只允许系统 OCR 和本机模型服务") { Toggle("仅本机处理",isOn:$model.settings.localOnly).labelsHidden().toggleStyle(.switch).interactivePointer() }
                Divider()
                LaunchAtLoginSetting()
                Divider()
                SettingRow(title:"后台常驻",detail:"关闭窗口后仍可通过菜单栏和全局快捷键使用") { Text("已启用").foregroundStyle(.secondary).font(.system(size:12)) }
            }.onChange(of:model.settings.localOnly) { model.saveSettings() }
        case .appearance:
            SettingsCard {
                SettingRow(title:"主题模式") {
                    SettingsTabs(title:"主题模式", selection:$model.settings.appearance, options:[
                        SettingsTab(value:"system",title:"跟随系统"), SettingsTab(value:"light",title:"浅色"), SettingsTab(value:"dark",title:"深色")
                    ]).frame(width:246)
                }
                Divider()
                SettingRow(title:"主题颜色") { HStack(spacing:8) { Circle().fill(AppStyle.accent).frame(width:18,height:18); Text("映译蓝").font(.system(size:12)).foregroundStyle(.secondary) } }
            }.onChange(of:model.settings.appearance) { model.saveSettings() }
        case .capture:
            SettingsCard {
                SettingRow(title:"显示鼠标光标",detail:"将截图时的光标包含在图片中") { Toggle("显示鼠标光标",isOn:$model.settings.captureCursor).labelsHidden().toggleStyle(.switch).interactivePointer() }
                Divider()
                SettingRow(title:"显示选区信息",detail:"在选区上方显示坐标、像素尺寸和操作提示") { Toggle("显示选区信息",isOn:$model.settings.captureInfo).labelsHidden().toggleStyle(.switch).interactivePointer() }
                Divider()
                SettingRow(title:"显示放大镜",detail:"框选及调整边界时辅助精确定位") { Toggle("显示放大镜",isOn:$model.settings.captureMagnifier).labelsHidden().toggleStyle(.switch).interactivePointer() }
                Divider()
                SettingRow(title:"自动识别窗口",detail:"悬停时高亮指针下的窗口，单击即选中该窗口") { Toggle("自动识别窗口",isOn:$model.settings.captureWindowDetection).labelsHidden().toggleStyle(.switch).interactivePointer() }
                Divider()
                SettingRow(title:"选区颜色",detail:"选区边框和八个调整方块的颜色") {
                    HStack(spacing:8) {
                        AnchoredColorPicker(title:"选区颜色",hex:$model.settings.captureSelectionColor)
                        if model.settings.captureSelectionColor.uppercased() != "#2F80E7" { Button("恢复默认") { model.settings.captureSelectionColor = "#2F80E7" }.buttonStyle(.link).font(.system(size:11)).interactivePointer() }
                    }
                }
                Divider()
                SettingRow(title:"复制后结束截图") { Toggle("复制后结束截图",isOn:$model.settings.copyClosesCapture).labelsHidden().toggleStyle(.switch).interactivePointer() }
            }.onChange(of:model.settings.captureCursor) { model.saveSettings() }.onChange(of:model.settings.captureInfo) { model.saveSettings() }.onChange(of:model.settings.captureMagnifier) { model.saveSettings() }.onChange(of:model.settings.captureWindowDetection) { model.saveSettings() }.onChange(of:model.settings.captureSelectionColor) { model.saveSettings() }.onChange(of:model.settings.copyClosesCapture) { model.saveSettings() }
            SettingsCard {
                SettingRow(title:"长截图默认方向",detail:"进入长截图后默认按纵向或横向拼接") {
                    SettingsTabs(title:"长截图默认方向",selection:$model.settings.scrollCaptureAxis,options:ScrollCaptureAxis.allCases.map {
                        SettingsTab(value:$0,title:$0.title)
                    }).frame(width:164)
                }
            }.onChange(of:model.settings.scrollCaptureAxis) { model.saveSettings() }
            captureToolbarSettings
            Text("拖动框选或单击窗口，框选后在原位标注。双击选区或按 Return 复制，Esc 退出截图；选“选择”工具可重新调整选区，方向键微调位置。").font(.system(size:11)).foregroundStyle(.secondary)
        case .pin: pinSettings
        case .save:
            SettingsCard {
                SettingRow(title:"默认图片格式") {
                    SettingsTabs(title:"默认图片格式",selection:$model.settings.imageFormat,options:[
                        SettingsTab(value:"png",title:"PNG · 无损"),SettingsTab(value:"jpg",title:"JPEG · 较小")
                    ]).frame(width:246)
                }
                Divider()
                SettingRow(title:"保存位置",detail:"每次保存时选择文件夹与文件名") { Text("另存为").font(.system(size:12)).foregroundStyle(.secondary) }
                Divider()
                SettingRow(title:"截图历史",detail:"不自动保存屏幕内容到磁盘") { Text("不保留").font(.system(size:12)).foregroundStyle(.secondary) }
            }.onChange(of:model.settings.imageFormat) { model.saveSettings() }
        case .shortcuts: shortcutSettings
        case .ocr: EngineSettingsCard(model:model,config:$model.settings.ocr,key:"ocr")
        case .translation: EngineSettingsCard(model:model,config:$model.settings.translation,key:"translation")
        case .about: AppUpdateSettings(updates: model.updates)
        }
    }
    private var savedCaptureSettings: Binding<UserSettings> {
        Binding(get: { model.settings }, set: { settings in
            model.settings = settings
            model.saveSettings()
        })
    }
    private var captureToolbarSettings: some View {
        let settings = savedCaptureSettings
        return VStack(alignment:.leading,spacing:18) {
            SettingsCard {
                SettingRow(title:"显示底部工具栏",detail:"标注、复制、保存、长截图与录制") {
                    Toggle("显示底部工具栏",isOn:settings.captureMainToolbar).labelsHidden().toggleStyle(.switch).interactivePointer()
                }
                Divider()
                SettingsDisclosure(title:"自定义底部功能与顺序") {
                    CaptureToolbarEditor(configuration: settings.captureToolbar, axis: .horizontal,
                                         order: \.mainItems, hidden: \.hiddenMainItems,
                                         title: { $0.title }, symbol: { $0.symbol }, hasShapeMenu: { $0 == .shape })
                }
            }
            SettingsCard {
                SettingRow(title:"显示右侧操作栏",detail:"截图圆角、文字识别、翻译和刷新") {
                    Toggle("显示右侧操作栏",isOn:settings.captureSideToolbar).labelsHidden().toggleStyle(.switch).interactivePointer()
                }
                Divider()
                SettingsDisclosure(title:"自定义右侧功能与顺序") {
                    CaptureToolbarEditor(configuration: settings.captureToolbar, axis: .vertical,
                                         order: \.sideItems, hidden: \.hiddenSideItems,
                                         title: { $0.title }, symbol: { $0.symbol })
                }
            }
            HStack(alignment:.top,spacing:12) {
                Text("单独隐藏的功能可在“更多操作”中使用；底部栏开启时保留拖动手柄与“更多操作”。两栏都关闭时，仍可按 Return 复制、Esc 退出。")
                    .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                Button("恢复两栏默认") {
                    var defaults = model.settings
                    defaults.captureMainToolbar = true
                    defaults.captureSideToolbar = true
                    defaults.captureToolbar = CaptureToolbarConfiguration()
                    settings.wrappedValue = defaults
                }.interactivePointer().font(.system(size:11)).fixedSize()
            }
        }
    }
    private var pinSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 24) {
                pinPreview(selected: false)
                pinPreview(selected: true)
            }.frame(maxWidth: .infinity).padding(.vertical, 12)
            SettingsCard {
                SettingRow(title: "显示边框", detail: "未选中时也能辨认贴图边缘") { Toggle("显示边框", isOn: $model.settings.pinAppearance.borderEnabled).labelsHidden().toggleStyle(.switch).interactivePointer() }
                if model.settings.pinAppearance.borderEnabled {
                    Divider()
                    SettingRow(title: "边框颜色") { AnchoredColorPicker(title:"边框颜色",hex:$model.settings.pinAppearance.borderColor) }
                    Divider()
                    SettingRow(title: "边框宽度") { pinWidth(\.borderWidth, label: "边框宽度") }
                }
                Divider()
                SettingRow(title: "窗口阴影", detail: "使用 macOS 原生投影") { Toggle("窗口阴影", isOn: $model.settings.pinAppearance.shadowEnabled).labelsHidden().toggleStyle(.switch).interactivePointer() }
            }
            SettingsCard {
                SettingRow(title: "选中高亮", detail: "点击贴图时显示，切换到其他窗口后消失") {
                    SettingsTabs(title:"选中高亮",selection:$model.settings.pinAppearance.highlightStyle,
                                 options:PinHighlightStyle.allCases.map { SettingsTab(value:$0,title:$0.title) }).frame(width:216)
                }
                if model.settings.pinAppearance.highlightStyle != .none {
                    Divider()
                    SettingRow(title: "高亮颜色") { AnchoredColorPicker(title:"高亮颜色",hex:$model.settings.pinAppearance.highlightColor) }
                    Divider()
                    SettingRow(title: "高亮宽度") { pinWidth(\.highlightWidth, label: "高亮宽度") }
                }
            }
            Text("修改会立即应用于所有贴图，并作为新贴图的默认样式。边框、高亮和阴影仅用于桌面显示，不会写入复制或保存的图片。右键菜单可临时调整当前贴图。").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack { Spacer(); Button("恢复默认样式") { model.settings.pinAppearance = PinAppearance() }.interactivePointer() }
        }.onChange(of: model.settings.pinAppearance) { model.saveSettings() }
            .animation(reduceMotion ? nil : .easeInOut(duration:0.18),value:model.settings.pinAppearance.borderEnabled)
            .animation(reduceMotion ? nil : .easeInOut(duration:0.18),value:model.settings.pinAppearance.highlightStyle)
    }
    private func pinWidth(_ key: WritableKeyPath<PinAppearance, Double>, label: String) -> some View {
        HStack(spacing: 8) {
            ControlSlider(value: Binding(get: { model.settings.pinAppearance[keyPath: key] }, set: { model.settings.pinAppearance[keyPath: key] = $0 }), range: 1...6, label: label).frame(width: 120)
            Text("\(Int(model.settings.pinAppearance[keyPath: key])) pt").monospacedDigit().frame(width: 34)
        }.font(.system(size: 12))
    }
    private func pinPreview(selected: Bool) -> some View {
        let appearance = model.settings.pinAppearance
        let highlighted = selected && appearance.highlightStyle != .none
        let color = Color(nsColor: PinAppearance.color(highlighted ? appearance.highlightColor : appearance.borderColor))
        let width = highlighted ? appearance.highlightWidth : appearance.borderEnabled ? appearance.borderWidth : 0
        return VStack(spacing: 14) {
            ZStack {
                Rectangle().fill(AppStyle.card)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) { InterfaceIcon(symbol: "viewfinder"); Text("映译贴图").fontWeight(.medium) }.font(.system(size: 12))
                    Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 4)
                    Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 64, height: 4)
                }.padding(18)
                Rectangle().strokeBorder(color, lineWidth: width).shadow(color: highlighted && appearance.highlightStyle == .glow ? color.opacity(0.75) : .clear, radius: 5)
            }.frame(width: 164, height: 94).shadow(color: appearance.shadowEnabled ? .black.opacity(0.18) : .clear, radius: 9, y: 4)
            Text(selected ? "选中" : "未选中").font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var shortcutSettings: some View {
        VStack(alignment:.leading,spacing:17) {
            SettingsCard {
                ForEach(ShortcutAction.allCases) { action in
                    HStack(spacing:14) {
                        VStack(alignment:.leading,spacing:6) { Text(action.title).font(.system(size:13,weight:.medium)); Text(action.detail).font(.system(size:10)).foregroundStyle(.secondary) }
                        Spacer()
                        ShortcutRecorder(binding:model.settings.shortcuts[action.rawValue],onRecord:{ model.updateShortcut(action,binding:$0) },onRecording:{ model.suspendShortcuts?($0) }).frame(width:200,height:35)
                        Button { model.updateShortcut(action,binding:nil) } label: { InterfaceIcon(symbol:"xmark.circle").font(.system(size:15)).foregroundStyle(.secondary) }.buttonStyle(.plain).help("清除\(action.title)快捷键").accessibilityLabel("清除\(action.title)快捷键").interactivePointer().disabled(model.settings.shortcuts[action.rawValue] == nil)
                    }.padding(.vertical,17)
                    if action != ShortcutAction.allCases.last { Divider() }
                }
            }
            if !model.shortcutMessage.isEmpty { Label { Text(model.shortcutMessage) } icon: { InterfaceIcon(symbol:model.shortcutFailure ? "exclamationmark.circle" : "checkmark.circle.fill") }.font(.system(size:12)).foregroundStyle(model.shortcutFailure ? Color.orange : Color.green) }
            else { Text(model.hotkeyStatus).font(.system(size:11)).foregroundStyle(.secondary) }
            Text("支持 ⌘ / ⌃ / ⌥ 组合键或单独的 F1–F20。录制时按 Esc 取消；快捷键只有通过系统注册后才会保存。菜单栏入口始终保留。").font(.system(size:11)).foregroundStyle(.secondary)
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

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { VStack(alignment:.leading,spacing:0,content:content).padding(.horizontal,22).background(AppStyle.card,in:RoundedRectangle(cornerRadius:12)) }
}
struct SettingRow<Content: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder let content: () -> Content
    var body: some View {
        HStack(spacing:20) { VStack(alignment:.leading,spacing:7) { Text(title).font(.system(size:13)); if !detail.isEmpty { Text(detail).font(.system(size:10)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) } }; Spacer(minLength:10); content() }.padding(.vertical,19)
    }
}
struct EngineSettingsCard: View {
    @ObservedObject var model: AppModel
    @Binding var config: EngineConfig
    let key: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var availableModes: [EngineMode] { key == "ocr" ? [.systemOCR, .localService] : [.localService] }
    private var loadingModels: Bool { model.modelLoading.contains(key) }
    private var modelIDs: [String] {
        var seen = Set<String>()
        return ([config.model] + (model.modelLists[key] ?? []))
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())]) {
                ForEach(availableModes) { mode in
                    Button {
                        if config.mode == .remoteAPI {
                            config = EngineConfig(mode: mode, instruction: config.instruction)
                        } else {
                            config.mode = mode
                        }
                    } label: {
                        VStack(alignment:.leading,spacing:10) {
                            HStack {
                                InterfaceIcon(symbol: mode == .systemOCR ? "apple.logo" : "desktopcomputer").font(.system(size:18))
                                Spacer()
                                if config.mode == mode { InterfaceIcon(symbol:"checkmark.circle.fill").font(.system(size:13)) }
                            }
                            Text(mode == .systemOCR ? "系统识别" : "本地模型").font(.system(size:13,weight:.medium))
                            Text(mode == .systemOCR ? "即开即用 · 离线" : "LM Studio 等").font(.system(size:10)).foregroundStyle(.secondary)
                        }
                        .padding(16).frame(maxWidth:.infinity,alignment:.leading)
                        .foregroundStyle(config.mode == mode ? AppStyle.accent : .primary)
                        .background(AppStyle.card,in:RoundedRectangle(cornerRadius:11))
                        .overlay(RoundedRectangle(cornerRadius:11).stroke(config.mode == mode ? AppStyle.accent : Color.primary.opacity(0.06),lineWidth:config.mode == mode ? 1.5 : 1))
                        .contentShape(RoundedRectangle(cornerRadius:11))
                    }
                    .buttonStyle(.plain).interactivePointer()
                    .accessibilityAddTraits(config.mode == mode ? .isSelected : [])
                }
            }
            if config.mode == .remoteAPI {
                Label { Text(EngineMode.remoteUnavailableMessage) } icon: { InterfaceIcon(symbol:"lock.shield") }
                    .font(.system(size:11)).foregroundStyle(.secondary)
            } else if config.mode == .systemOCR {
                SettingsCard {
                    SettingRow(title:"macOS 文字识别",detail:"中文和英文在本机处理，无需密钥或模型服务") {
                        InterfaceIcon(symbol:"checkmark.shield.fill").font(.system(size:20)).foregroundStyle(.green)
                    }
                }.transition(.opacity)
            } else {
                serviceSettings.transition(.opacity)
                SettingsCard {
                    SettingsDisclosure(title:"自定义指令（可选）") {
                        TextField("留空使用内置任务指令",text:$config.instruction,axis:.vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(3...5)
                            .accessibilityLabel("自定义指令")
                        Text(key == "translation" ? "使用 {source} 和 {target} 代表源语言与目标语言。" : "所选模型须实际支持图像输入。")
                            .font(.system(size:10)).foregroundStyle(.secondary).padding(.vertical,10)
                    }
                }.transition(.opacity)
            }
            HStack {
                if model.status == "设置已保存" {
                    Text("设置已保存").font(.system(size:11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("保存设置") { model.saveSettings() }.buttonStyle(.borderedProminent).controlSize(.large).interactivePointer()
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration:0.18),value:config.mode)
    }

    private var serviceSettings: some View {
        SettingsCard {
            SettingRow(title:"服务地址") {
                TextField("http://127.0.0.1:1234/v1",text:$config.baseURL)
                    .textFieldStyle(.roundedBorder).frame(maxWidth:330).accessibilityLabel("服务地址")
            }
            Divider()
            SettingRow(title:"模型",detail:"读取模型列表，或手动填写 ID") {
                VStack(alignment:.leading,spacing:9) {
                    HStack(spacing:8) {
                        Picker("模型列表",selection:$config.model) {
                            Text(modelIDs.isEmpty ? "读取后选择模型" : "选择模型").tag("")
                            ForEach(modelIDs,id:\.self) { Text($0).tag($0) }
                        }
                        .labelsHidden().frame(maxWidth:.infinity)
                        .interactivePointer().disabled(modelIDs.isEmpty)
                        .accessibilityLabel("模型列表")
                        Button { model.loadModels(for:key) } label: {
                            HStack(spacing:5) {
                                if loadingModels { ProgressView().controlSize(.small) }
                                Text(loadingModels ? "读取中" : "读取模型")
                            }
                        }
                        .interactivePointer().disabled(loadingModels)
                        .accessibilityLabel(loadingModels ? "正在读取模型" : "读取模型")
                    }
                    TextField("手动填写模型 ID",text:$config.model)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("模型 ID")
                }.frame(maxWidth:330)
            }
            if let state = model.probeStatus[key], !state.isEmpty {
                let isSuccess = state.hasPrefix("已连接")
                Text(state).font(.system(size:11))
                    .foregroundStyle(isSuccess ? .green : .orange)
                    .fixedSize(horizontal:false,vertical:true).padding(.bottom,16)
            } else if modelIDs.isEmpty && config.mode == .localService {
                Text("请先在 LM Studio 左侧 Developer 页面启动服务（仅加载模型不会开启端口），再点“读取模型”。")
                    .font(.system(size:11)).foregroundStyle(.secondary).padding(.bottom,16)
            }
        }
    }
}
