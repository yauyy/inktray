import SwiftUI
import AppKit

private typealias ViewState<Value> = SwiftUI.State<Value>

enum AppStyle {
    static let accent = Color(red: 8/255, green: 127/255, blue: 1)
    static let canvas = Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua ? NSColor(red:0.10,green:0.12,blue:0.16,alpha:1) : NSColor(red:0.953,green:0.965,blue:0.990,alpha:1) })
    static let card = Color(nsColor: .controlBackgroundColor)
}

/// Apply to action controls, leaving text editing and canvas cursors native.
struct InteractivePointer: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View {
        content.pointerStyle(enabled ? .link : .default)
    }
}

extension View {
    func interactivePointer() -> some View { modifier(InteractivePointer()) }
}

struct RootView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        Group {
            if model.page == .settings { PreferencesView(model: model) }
            else if model.page == .image, let document = model.document { EditorView(model: model, document: document) }
            else { TranslationView(model: model) }
        }.tint(AppStyle.accent)
    }
}

struct IconButton: View {
    let symbol: String, title: String
    var selected = false
    var hovered: Bool? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) { InterfaceIcon(symbol: symbol).frame(width: 32,height: 32).contentShape(Rectangle()) }
            .buttonStyle(IconButtonStyle(selected: selected, hovered: hovered)).help(title).accessibilityLabel(title)
    }
}

/// Shared 32 pt icon control: hover lifts the icon and shows a soft
/// background, press deepens it, selection keeps the accent tint. All
/// states differ in both shape fill and icon color, never color alone.
struct IconButtonStyle: ButtonStyle {
    var selected = false
    var hovered: Bool? = nil
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, selected: selected, hovered: hovered)
    }
    private struct IconButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let hovered: Bool?
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false
        private var isHovered: Bool { hovered ?? hovering }
        var body: some View {
            let active = enabled && (isHovered || configuration.isPressed)
            configuration.label
                .foregroundStyle(selected ? AppStyle.accent : Color.primary.opacity(active ? 0.95 : 0.75))
                .background(fill, in: RoundedRectangle(cornerRadius: 7))
                .opacity(enabled ? 1 : 0.35)
                .pointerStyle(enabled ? .link : .default)
                .onHover { if hovered == nil { hovering = $0 } }
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
        private var fill: Color {
            guard enabled else { return selected ? AppStyle.accent.opacity(0.08) : .clear }
            if selected { return AppStyle.accent.opacity(configuration.isPressed ? 0.24 : isHovered ? 0.17 : 0.11) }
            return Color.primary.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.08 : 0)
        }
    }
}

/// The same hover surface for menu buttons, which cannot take a ButtonStyle.
struct IconHoverBackground: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovering = false
    func body(content: Content) -> some View {
        content
            .pointerStyle(enabled ? .link : .default)
            .background(Color.primary.opacity(enabled && hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
struct InlineNotice: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let error = model.error {
            HStack(alignment: .top, spacing: 8) {
                InterfaceIcon(symbol: "exclamationmark.circle").foregroundStyle(.orange)
                Text(error).font(.system(size:12)).textSelection(.enabled)
                Spacer(minLength: 4)
                if model.screenCapturePermissionIssue {
                    VStack(alignment:.trailing,spacing:6) {
                        Button("打开系统设置") { model.openScreenCaptureSettings() }.interactivePointer()
                        Button("重启当前版本") { model.onScreenCaptureRestartRequested?() }.interactivePointer()
                        Button("定位当前应用") { model.revealCurrentApplication() }.interactivePointer()
                    }.buttonStyle(.plain).font(.system(size:12,weight:.medium)).foregroundStyle(AppStyle.accent).fixedSize()
                }
                Button { model.error = nil } label: { InterfaceIcon(symbol: "xmark").font(.system(size:10,weight:.semibold)) }.buttonStyle(.plain).interactivePointer().accessibilityLabel("关闭提示")
            }.padding(12).background(Color.orange.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
        }
    }
}

struct TranslationView: View {
    @ObservedObject var model: AppModel
    @ViewState private var expanded = false
    @ViewState private var showsHistory = false
    @ViewState private var sourceFocused = false
    private let languages = [("zh-Hans","中文(简体)"),("zh-Hant","中文(繁体)"),("en","英语"),("ja","日语"),("ko","韩语"),("fr","法语"),("de","德语")]
    private var canTranslate: Bool { model.translationReady && !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.isBusy && !model.mediaActive }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Spacer().frame(height: 45)
                    .overlay { TranslationWindowDragArea() }
                Button("翻译记录") { showsHistory = true }
                    .font(.system(size: 12, weight: .medium))
                    .controlSize(.regular).interactivePointer()
                    .keyboardShortcut("H", modifiers: [.command, .shift])
                    .padding(.trailing, 6)
                IconButton(symbol: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", title: "切换对照布局", selected: expanded) { expanded.toggle() }
                IconButton(symbol: model.translationPinned ? "pin.fill" : "pin", title: "窗口置顶", selected: model.translationPinned) { model.translationPinned.toggle() }
                Menu {
                    Button("打开图片…") { model.openImage() }
                    Picker("翻译领域", selection: $model.translationDomain) {
                        ForEach(["通用领域", "技术文档", "日常交流"], id: \.self) { Text($0).tag($0) }
                    }
                    Divider()
                    Button("翻译设置…") { model.openSettings(.translation) }
                } label: {
                    Image(nsImage: InterfaceIcons.image(symbol: "ellipsis")).frame(width: 32, height: 32)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作").accessibilityLabel("更多操作").modifier(IconHoverBackground())
            }.padding(.leading, 84).padding(.trailing, 14).frame(height: 45)
            HStack(spacing: 12) {
                languageMenu(value: $model.sourceLanguage, source: true)
                Button { model.swapLanguages() } label: { InterfaceIcon(symbol: "arrow.left.arrow.right").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).interactivePointer().help("交换语言").accessibilityLabel("交换语言").disabled(model.sourceLanguage == "auto")
                languageMenu(value: $model.targetLanguage, source: false)
                Spacer(minLength: 0)
            }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 14)
            InlineNotice(model: model).padding(.horizontal, 20)
            TranslationSpeechNotice(speech: model.speech).padding(.horizontal, 20)
            if model.showSourceImage, let document = model.document {
                HStack(spacing: 10) {
                    if let image = document.flattened() {
                        Image(nsImage: NSImage(cgImage: image, size: document.size)).resizable().scaledToFit()
                            .frame(width: 52, height: 32).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Text("截图原文").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("重新识别") { model.recognize() }.buttonStyle(.plain).interactivePointer().font(.system(size: 12)).disabled(model.isBusy)
                    IconButton(symbol: "xmark", title: "收起原图") { model.showSourceImage = false }
                }.padding(.horizontal, 10).padding(.vertical, 5)
                    .background(AppStyle.card, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            if expanded {
                HStack(spacing: 12) { inputPanel; outputPanel }.padding(.horizontal, 20)
            } else {
                VStack(spacing: 12) {
                    inputPanel
                    if !model.translatedText.isEmpty || model.isBusy { outputPanel }
                }.padding(.horizontal, 20)
            }
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }.background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showsHistory) {
            TranslationHistoryView(model: model) { code in
                languages.first(where: { $0.0 == code })?.1 ?? (code == "auto" ? "自动检测" : code)
            }
        }
        .onChange(of: model.translationDomain) { model.translationInputsChanged() }
        .onDisappear { model.speech.stop() }
    }
    private func languageMenu(value: Binding<String>, source: Bool) -> some View {
        let automaticTitle = source ? "自动检测" : "自动选择"
        return ChoiceMenu(value: value, options: [("auto", automaticTitle)] + languages,
                          accessibility: source ? "原文语言" : "译文语言", capsule: false,
                          selectedTitle: source ? nil : automaticTargetTitle)
    }
    private var automaticTargetTitle: String? {
        guard model.targetLanguage == "auto",
              model.sourceLanguage != "auto" || !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let title = languages.first(where: { $0.0 == model.effectiveTargetLanguage })?.1 else { return nil }
        return "\(title) · 自动"
    }
    private var inputPanel: some View {
        VStack(spacing: 0) {
            HStack {
                panelTitle("原文")
                Spacer()
            }.frame(height: 28).padding(.horizontal, 18).padding(.top, 6)
            TranslationTextArea(text: $model.sourceText, placeholder: "输入或粘贴文字",
                                onFocusChange: { sourceFocused = $0 })
                .frame(minHeight: model.translatedText.isEmpty && !model.isBusy ? 135 : 60)
            if !model.sourceText.isEmpty {
                TranslationReadingFooter(speech: model.speech, settings: $model.settings.speech,
                                         text: model.sourceText, language: model.sourceLanguage, target: .source,
                                         onClear: { model.sourceText = ""; model.showSourceImage = false },
                                         onSettingsChanged: { model.saveSettings() })
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(TranslationPanelSurface(editable: true, focused: sourceFocused))
    }
    private var outputPanel: some View {
        VStack(spacing: 0) {
            HStack {
                panelTitle("译文")
                Spacer()
                if !model.translatedText.isEmpty {
                    Button { model.copyText(model.translatedText) } label: {
                        InterfaceIcon(symbol: "document.on.document", size: 16)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }.buttonStyle(IconButtonStyle()).help("复制译文").accessibilityLabel("复制译文")
                }
            }.frame(height: 28).padding(.leading, 18).padding(.trailing, 12).padding(.top, 6)
            if model.isBusy {
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text(model.status).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") { model.cancelTask() }.buttonStyle(.plain).interactivePointer()
                }.padding(18)
                Spacer()
            } else {
                TranslationTextArea(text: .constant(model.translatedText), placeholder: "译文将显示在这里", editable: false, accessibilityLabel: "译文")
                if !model.translatedText.isEmpty {
                    TranslationReadingFooter(speech: model.speech, settings: $model.settings.speech,
                                             text: model.translatedText, language: model.effectiveTargetLanguage, target: .translation,
                                             onSettingsChanged: { model.saveSettings() })
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 125, maxHeight: .infinity, alignment: .topLeading)
            .modifier(TranslationPanelSurface(editable: false))
    }
    private func panelTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
    private var footer: some View {
        HStack(spacing: 16) {
            if !model.translationReady {
                Button("配置翻译引擎") { model.openSettings(.translation) }
                    .buttonStyle(.plain).interactivePointer().font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("截图取字") { model.captureRegion(intent: .ocr, ocrDestination: .translation) }
                .buttonStyle(.plain).interactivePointer().font(.system(size: 12)).disabled(model.isCapturing || model.isBusy)
            Button("截图翻译") { model.captureRegion(intent: .translate, ocrDestination: .translation) }
                .buttonStyle(.plain).interactivePointer().font(.system(size: 12)).disabled(model.isCapturing || model.isBusy)
            Button { model.translate() } label: {
                Text("翻译").font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 20).frame(height: 32)
                    .foregroundStyle(canTranslate ? .white : Color(nsColor: .labelColor))
                    .background(canTranslate ? AppStyle.accent : Color(nsColor: .quaternaryLabelColor),
                                in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.borderless).interactivePointer().keyboardShortcut(.return, modifiers: .command)
                .disabled(!canTranslate)
        }
    }
}

private struct TranslationPanelSurface: ViewModifier {
    let editable: Bool
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        let fill = editable ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(0.035)
        let outline = focused ? Color(nsColor: .keyboardFocusIndicatorColor) : Color.primary.opacity(editable ? 0.24 : 0.12)
        content.background(fill, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(outline, lineWidth: focused ? 2 : 1).allowsHitTesting(false) }
    }
}

struct EditorView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var document: ImageDocument
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("图片编辑").font(.system(size:13,weight:.medium)); Text("\(document.image.width) × \(document.image.height) px").font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary); Spacer()
                Button("打开图片") { model.openImage() }.interactivePointer(); Button("重新截图") { model.captureRegion() }.interactivePointer(); IconButton(symbol:"gearshape",title:"设置") { model.openSettings(.capture) }
            }.padding(.horizontal,20).frame(height:48)
            InlineNotice(model:model).padding(.horizontal,16)
            ZStack(alignment:.bottom) {
                ImageCanvas(document:document)
                VStack(spacing:8) {
                    AnnotationOptions(document:document)
                    HStack(spacing:3) {
                        MarkTools(document:document)
                        Divider().frame(height:22)
                        IconButton(symbol:"text.viewfinder",title:"识别文字") { model.recognize() }.disabled(model.isBusy)
                        IconButton(symbol:"character.bubble",title:"截图翻译") { model.recognize(thenTranslate:true) }.disabled(model.isBusy)
                        IconButton(symbol:"square.and.arrow.down",title:"保存图片") { model.saveImage() }
                        IconButton(symbol:"document.on.document",title:"复制图片") { model.copyImage() }
                    }.padding(8).background(.regularMaterial,in:RoundedRectangle(cornerRadius:13)).overlay(RoundedRectangle(cornerRadius:13).stroke(Color.primary.opacity(0.08))).shadow(color:.black.opacity(0.12),radius:12,y:4)
                }.padding(.bottom,20)
            }
            HStack { Text(model.status).font(.system(size:10)).foregroundStyle(.secondary); Spacer(); Text("⌘Z 撤销 · ⌘⇧Z 重做").font(.system(size:10)).foregroundStyle(.tertiary) }.padding(.horizontal,20).frame(height:27)
        }.background(AppStyle.canvas)
    }
}
struct MarkTools: View {
    @ObservedObject var document: ImageDocument
    var includeCrop = true
    var body: some View {
        Group {
            IconButton(symbol: "cursorarrow", title: "选择", selected: document.tool == .select) { document.tool = .select }
            HStack(spacing: -2) {
                IconButton(symbol: document.tool == .ellipse ? "circle" : "rectangle", title: "形状", selected: [.rectangle,.ellipse].contains(document.tool)) { document.tool = document.tool == .ellipse ? .ellipse : .rectangle }
                Menu {
                    Button { document.tool = .rectangle } label: { Label { Text("矩形") } icon: { Image(nsImage: InterfaceIcons.image(symbol: "rectangle")) } }
                    Button { document.tool = .ellipse } label: { Label { Text("椭圆") } icon: { Image(nsImage: InterfaceIcons.image(symbol: "circle")) } }
                } label: { Image(nsImage: InterfaceIcons.image(symbol: "chevron.down", size: 12)).frame(width: 12, height: 28).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Color.primary.opacity(0.75)).help("选择形状").accessibilityLabel("选择形状").modifier(IconHoverBackground())
            }
            ForEach([MarkTool.pen,.arrow,.text,.number,.mosaic] + (includeCrop ? [.crop] : [])) { tool in
                IconButton(symbol: tool.symbol, title: tool.title, selected: document.tool == tool) { document.tool = tool }
            }
            Divider().frame(height:22)
            IconButton(symbol:"arrow.uturn.backward",title:"撤销") { document.undo() }.disabled(!document.canUndo && document.commitPendingText == nil)
            IconButton(symbol:"arrow.uturn.forward",title:"重做") { document.redo() }.disabled(!document.canRedo)
        }
    }
}
struct AnnotationOptions: View {
    @ObservedObject var document: ImageDocument
    var captureChrome = false
    var body: some View {
        if document.tool != .select && document.tool != .crop {
            HStack(spacing:9) {
                if document.tool == .mosaic {
                    ToolChoiceMenu(value: $document.obscureShape, options: ObscureShape.allCases.map { ($0, $0.title) }, label: "涂抹方式").frame(width:82)
                    ToolChoiceMenu(value: $document.obscureStyle, options: ObscureStyle.allCases.map { ($0, $0.title) }, label: "涂抹效果").frame(width:94)
                    if document.obscureShape == .brush {
                        AnnotationSizeControl(title:"粗细",value:$document.brushSize,range:AnnotationDefaults.brushSizeRange,sliderStep:2,label:"涂抹画笔粗细",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    }
                    if document.obscureStyle == .solid { colors }
                    else {
                        Text("强度").font(.system(size:11)).foregroundStyle(.secondary)
                        ControlSlider(value:$document.obscureStrength,range:1...100,label:"涂抹强度").frame(width:80)
                    }
                } else {
                    if document.tool == .text {
                        Button { document.textBold.toggle() } label: { InterfaceIcon(symbol: "bold").frame(width:24,height:24).contentShape(Rectangle()).background(document.textBold ? AppStyle.accent.opacity(0.14) : .clear,in:RoundedRectangle(cornerRadius:4)) }.buttonStyle(.plain).interactivePointer().help("粗体").accessibilityLabel("文字粗体")
                        AnnotationSizeControl(title:"字号",value:$document.fontSize,range:AnnotationDefaults.fontSizeRange,label:"文字字号")
                    } else if document.tool == .number {
                        AnnotationSizeControl(title:"大小",value:$document.numberDiameter,range:AnnotationDefaults.numberDiameterRange,label:"序号大小",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    } else {
                        AnnotationSizeControl(title:"粗细",value:$document.lineWidth,range:AnnotationDefaults.lineWidthRange,sliderStep:0.5,label:"线宽",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    }
                    Divider().frame(height:18)
                    colors
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 8)
            .modifier(AnnotationOptionsSurface(captureChrome: captureChrome))
        }
    }
    private var colors: some View {
        HStack(spacing:6) {
            ForEach([NSColor.systemRed,.systemBlue,.systemGreen,.systemYellow,.white,.black],id:\.self) { color in
                Button { document.color = color } label: {
                    Circle().fill(Color(nsColor:color)).frame(width:15,height:15).overlay(Circle().stroke(.gray.opacity(0.3))).padding(3).contentShape(Rectangle()).overlay(Circle().stroke(document.color == color ? AppStyle.accent : .clear,lineWidth:1.5))
                }.buttonStyle(.plain).interactivePointer().accessibilityLabel(color.accessibilityName)
            }
        }
    }
}

private struct AnnotationOptionsSurface: ViewModifier {
    let captureChrome: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if captureChrome { content.modifier(CaptureToolbarSurface(cornerRadius: 10)) }
        else { content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).shadow(color: .black.opacity(0.07), radius: 8, y: 3) }
    }
}

struct ChoiceMenu: View {
    @Binding var value: String
    let options: [(String,String)]
    let accessibility: String
    var capsule = true
    var selectedTitle: String? = nil
    @ViewState private var showing = false
    var body: some View {
        let title = selectedTitle ?? options.first { $0.0 == value }?.1 ?? value
        Button { showing.toggle() } label: {
            HStack(spacing:14) { Text(title).font(.system(size:14,weight:.medium)); InterfaceIcon(symbol:"chevron.down", size:12).foregroundStyle(.secondary) }.foregroundStyle(Color.primary).padding(.horizontal,capsule ? 15 : 2).frame(height:36).background(capsule ? Color.primary.opacity(0.045) : .clear,in:Capsule())
        }.buttonStyle(.plain).interactivePointer().accessibilityLabel(accessibility).accessibilityValue(title).popover(isPresented:$showing,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:2) { ForEach(options,id:\.0) { option in Button { value = option.0; showing = false } label: { HStack { Text(option.1); Spacer(); if value == option.0 { InterfaceIcon(symbol:"checkmark").foregroundStyle(AppStyle.accent) } }.font(.system(size:13)).padding(.horizontal,10).frame(height:30).contentShape(Rectangle()) }.buttonStyle(.plain).interactivePointer() } }.padding(6).frame(width:160)
        }
    }
}
