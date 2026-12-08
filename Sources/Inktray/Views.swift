import SwiftUI
import AppKit

private typealias ViewState<Value> = SwiftUI.State<Value>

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
        Button(action: action) { InterfaceIcon(symbol: symbol).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).contentShape(Rectangle()) }
            .buttonStyle(IconButtonStyle(selected: selected, hovered: hovered))
            .appControlFocus(radius: AppStyle.Radius.control).help(title).accessibilityLabel(title)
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
                .background(fill, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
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
            .background(Color.primary.opacity(enabled && hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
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
                Text(error).font(AppStyle.Fonts.compact).textSelection(.enabled)
                Spacer(minLength: 4)
                if model.screenCapturePermissionIssue {
                    VStack(alignment:.trailing,spacing:6) {
                        Button("打开系统设置") { model.openScreenCaptureSettings() }.interactivePointer()
                        Button("重启当前版本") { model.onScreenCaptureRestartRequested?() }.interactivePointer()
                        Button("定位当前应用") { model.revealCurrentApplication() }.interactivePointer()
                    }.buttonStyle(.plain).font(AppStyle.Fonts.compact.weight(.medium)).foregroundStyle(AppStyle.accent).fixedSize()
                }
                IconButton(symbol: "xmark", title: "关闭提示") { model.error = nil }
            }.padding(AppStyle.Space.md).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous))
        }
    }
}

struct TranslationView: View {
    @ObservedObject var model: AppModel
    @ViewState private var expanded = false
    @ViewState private var showsHistory = false
    @ViewState private var sourceFocused = false
    @ViewState private var submitHovered = false
    private let languages = [("zh-Hans","中文(简体)"),("zh-Hant","中文(繁体)"),("en","英语"),("ja","日语"),("ko","韩语"),("fr","法语"),("de","德语")]
    private var canTranslate: Bool { model.translationReady && !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.isBusy && !model.mediaActive }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Space.xs) {
                Spacer().frame(height: 44)
                    .overlay { TranslationWindowDragArea() }
                IconButton(symbol: "history", title: "翻译记录") { showsHistory = true }
                    .keyboardShortcut("H", modifiers: [.command, .shift])
                    .accessibilityIdentifier("translation-history")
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
                    InterfaceIcon(symbol: "ellipsis").frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .appControlFocus(radius: AppStyle.Radius.control)
                .modifier(IconHoverBackground())
                .help("更多操作").accessibilityLabel("更多操作")
            }.padding(.leading, 84).padding(.trailing, AppStyle.Space.lg).frame(height: 44)
            HStack(spacing: AppStyle.Space.sm) {
                languageMenu(value: $model.sourceLanguage, source: true)
                IconButton(symbol: "arrow.left.arrow.right", title: "交换语言") { model.swapLanguages() }
                    .disabled(model.sourceLanguage == "auto")
                languageMenu(value: $model.targetLanguage, source: false)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, AppStyle.Space.xl)
            .padding(.top, AppStyle.Space.xs)
            .padding(.bottom, AppStyle.Space.md)
            InlineNotice(model: model).padding(.horizontal, AppStyle.Space.xl)
            TranslationSpeechNotice(speech: model.speech).padding(.horizontal, AppStyle.Space.xl)
            if model.showSourceImage, let document = model.document {
                HStack(spacing: AppStyle.Space.sm) {
                    if let image = document.flattened() {
                        Image(nsImage: NSImage(cgImage: image, size: document.size)).resizable().scaledToFit()
                            .frame(width: 52, height: 32).clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small))
                    }
                    Text("截图原文").font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
                    Spacer()
                    toolbarAction("重新识别", symbol: "refresh") { model.recognize() }.disabled(model.isBusy)
                    IconButton(symbol: "xmark", title: "收起原图") { model.showSourceImage = false }
                }.padding(.horizontal, AppStyle.Space.md).padding(.vertical, AppStyle.Space.xs)
                    .background(AppStyle.card, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
                    .padding(.horizontal, AppStyle.Space.xl).padding(.bottom, AppStyle.Space.sm)
            }
            ViewThatFits(in: .vertical) {
                translationPanels
                ScrollView { translationPanels }
            }
            footer.padding(.horizontal, AppStyle.Space.xl).padding(.vertical, AppStyle.Space.md)
        }.background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .sheet(isPresented: $showsHistory) {
            TranslationHistoryView(model: model) { code in
                languages.first(where: { $0.0 == code })?.1 ?? (code == "auto" ? "自动检测" : code)
            }
        }
        .onChange(of: model.translationDomain) { model.translationInputsChanged() }
        .onDisappear { model.speech.stop() }
    }
    @ViewBuilder private var translationPanels: some View {
        if expanded {
            HStack(spacing: AppStyle.Space.md) { inputPanel; outputPanel }
                .padding(.horizontal, AppStyle.Space.xl)
        } else {
            VStack(spacing: AppStyle.Space.md) {
                inputPanel
                if !model.translatedText.isEmpty || model.isBusy { outputPanel }
            }
            .padding(.horizontal, AppStyle.Space.xl)
        }
    }

    private func languageMenu(value: Binding<String>, source: Bool) -> some View {
        let options = [("auto", source ? "自动检测" : "自动选择")] + languages
        let title = source ? "原文语言" : "译文语言"
        let selected = options.first { $0.0 == value.wrappedValue }?.1 ?? value.wrappedValue
        return AppChoiceMenu(title: title, value: source ? selected : automaticTargetTitle ?? selected) {
            Picker(title, selection: value) {
                ForEach(options, id: \.0) { option in Text(verbatim: option.1).tag(option.0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .frame(width: 176)
        .accessibilityIdentifier(source ? "translation-source-language" : "translation-target-language")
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
            }.frame(height: AppStyle.Size.iconButton).padding(.horizontal, AppStyle.Space.lg).padding(.top, AppStyle.Space.xs)
            TranslationTextArea(text: $model.sourceText, placeholder: "输入或粘贴文字",
                                onFocusChange: { sourceFocused = $0 })
                .frame(minHeight: !expanded && model.translatedText.isEmpty && !model.isBusy ? 120 : 48)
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
                    IconButton(symbol: "document.on.document", title: "复制译文") { model.copyText(model.translatedText) }
                }
            }.frame(height: AppStyle.Size.iconButton).padding(.leading, AppStyle.Space.lg).padding(.trailing, AppStyle.Space.md).padding(.top, AppStyle.Space.xs)
            if model.isBusy {
                HStack(spacing: AppStyle.Space.sm) {
                    ProgressView().controlSize(.small)
                    Text(model.status).font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
                    Spacer()
                    toolbarAction("取消", symbol: "xmark") { model.cancelTask() }
                }.padding(AppStyle.Space.lg)
                Spacer()
            } else {
                TranslationTextArea(text: .constant(model.translatedText), placeholder: "译文将显示在这里", editable: false, accessibilityLabel: "译文")
                if !model.translatedText.isEmpty {
                    TranslationReadingFooter(speech: model.speech, settings: $model.settings.speech,
                                             text: model.translatedText, language: model.effectiveTargetLanguage, target: .translation,
                                             onSettingsChanged: { model.saveSettings() })
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 104, maxHeight: .infinity, alignment: .topLeading)
            .modifier(TranslationPanelSurface(editable: false))
    }
    private func panelTitle(_ title: String) -> some View {
        Text(title).font(AppStyle.Fonts.compact.weight(.medium)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
    private var footer: some View {
        HStack(spacing: AppStyle.Space.xs) {
            toolbarAction("截图取字", symbol: "ocr") { model.captureRegion(intent: .ocr, ocrDestination: .translation) }
                .disabled(model.isCapturing || model.isBusy)
            toolbarAction("截图翻译", symbol: "translate") { model.captureRegion(intent: .translate, ocrDestination: .translation) }
                .disabled(model.isCapturing || model.isBusy)
            Spacer(minLength: AppStyle.Space.sm)
            if !model.translationReady {
                toolbarAction("配置翻译引擎", symbol: "settings") { model.openSettings(.translation) }
            }
            Button { model.translate() } label: {
                HStack(spacing: AppStyle.Space.sm) {
                    Text("翻译").font(AppStyle.Fonts.button)
                    Text(verbatim: "⌘↩").font(AppStyle.Fonts.caption).opacity(0.8).accessibilityHidden(true)
                }
            }
            .buttonStyle(TranslationSubmitStyle(hovering: submitHovered))
            .onHover { submitHovered = $0 }
            .interactivePointer()
            .appControlFocus(radius: AppStyle.Size.control / 2)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canTranslate)
        }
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
}

private struct TranslationSubmitStyle: ButtonStyle {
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

private struct TranslationPanelSurface: ViewModifier {
    let editable: Bool
    var focused = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous)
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
            HStack(spacing: AppStyle.Space.sm) {
                Text("图片编辑").font(AppStyle.Fonts.heading)
                Text("\(document.image.width) × \(document.image.height) px")
                    .font(AppStyle.Fonts.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: AppStyle.Space.md)
                Button("打开图片") { model.openImage() }.appActionButton()
                Button("重新截图") { model.captureRegion() }.appActionButton()
                IconButton(symbol: "gearshape", title: "设置") { model.openSettings(.capture) }
            }
            .padding(.horizontal, AppStyle.Space.lg).padding(.vertical, AppStyle.Space.sm)
            InlineNotice(model: model).padding(.horizontal, AppStyle.Space.lg)
            ZStack(alignment:.bottom) {
                ImageCanvas(document:document)
                VStack(spacing: AppStyle.Space.sm) {
                    AnnotationOptions(document:document)
                    HStack(spacing:3) {
                        MarkTools(document:document)
                        Divider().frame(height:22)
                        CaptureChromeButton(symbol:"text.viewfinder",title:"识别文字") { model.recognize() }.disabled(model.isBusy)
                        CaptureChromeButton(symbol:"character.bubble",title:"截图翻译") { model.recognize(thenTranslate:true) }.disabled(model.isBusy)
                        CaptureChromeButton(symbol:"square.and.arrow.down",title:"保存图片") { model.saveImage() }
                        CaptureChromeButton(symbol:"document.on.document",title:"复制图片") { model.copyImage() }
                    }
                    .modifier(EditorToolbarSurface())
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("editor-annotation-toolbar")
                }.padding(.bottom, AppStyle.Space.lg)
            }
            HStack {
                Text(model.status).foregroundStyle(.secondary)
                Spacer()
                Text("⌘Z 撤销 · ⌘⇧Z 重做").foregroundStyle(.tertiary)
            }
            .font(AppStyle.Fonts.caption)
            .padding(.horizontal, AppStyle.Space.lg).padding(.vertical, AppStyle.Space.sm)
        }
        .background(AppStyle.canvas)
        .environment(\.captureToolbarSkin, model.settings.captureToolbarSkin)
        .modifier(KeyboardFocusPresentation())
    }
}
private struct EditorToolbarSurface: ViewModifier {
    @Environment(\.captureToolbarSkin) private var skin

    @ViewBuilder func body(content: Content) -> some View {
        if skin == .system {
            content.padding(AppStyle.Space.sm)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous).stroke(Color.primary.opacity(0.08)))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        } else {
            content.padding(.horizontal, 9).padding(.vertical, skin == .glass ? 1 : 7)
                .modifier(CaptureToolbarSurface(cornerRadius: AppStyle.Radius.panel))
        }
    }
}

struct MarkTools: View {
    @ObservedObject var document: ImageDocument
    var includeCrop = true
    @Environment(\.captureToolbarSkin) private var skin

    private static let drawingItems = CaptureMainToolbarItem.annotationItems.filter { $0.markTool != nil }

    var body: some View {
        Group {
            if skin == .glass {
                CaptureGlassToolRow(items: Self.drawingItems, cellWidth: 39, scale: 1,
                                    selected: document.tool == .ellipse ? .shape : Self.drawingItems.first { $0.markTool == document.tool },
                                    ellipse: document.tool == .ellipse,
                                    choose: { item in
                                        if item == .shape && document.tool == .ellipse { return }
                                        if let tool = item.markTool { document.tool = tool }
                                    }, chooseShape: { document.tool = $0 })
                    .coordinateSpace(name: "capture-glass-bar")
            } else {
                ForEach(Self.drawingItems) { CaptureAnnotationButton(document: document, item: $0) }
            }
            if includeCrop {
                CaptureChromeButton(symbol: MarkTool.crop.symbol, title: MarkTool.crop.title,
                                    selected: document.tool == .crop) { document.tool = .crop }
            }
            Divider().frame(height: 22)
            CaptureAnnotationButton(document: document, item: .undo)
            CaptureAnnotationButton(document: document, item: .redo)
        }
    }
}
struct AnnotationOptions: View {
    @ObservedObject var document: ImageDocument
    var captureChrome = false
    @Environment(\.captureToolbarSkin) private var skin
    var body: some View {
        if document.tool != .select && document.tool != .crop {
            HStack(spacing: AppStyle.Space.sm) {
                if document.tool == .mosaic {
                    ToolChoiceMenu(value: $document.obscureShape, options: ObscureShape.allCases.map { ($0, $0.title) }, label: "涂抹方式").frame(width:82)
                    ToolChoiceMenu(value: $document.obscureStyle, options: ObscureStyle.allCases.map { ($0, $0.title) }, label: "涂抹效果").frame(width:94)
                    if document.obscureShape == .brush {
                        AnnotationSizeControl(title:"粗细",value:$document.brushSize,range:AnnotationDefaults.brushSizeRange,sliderStep:2,label:"涂抹画笔粗细",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    }
                    if document.obscureStyle == .solid { AnnotationColorSwatches(document: document) }
                    else {
                        Text("强度").font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                        ControlSlider(value:$document.obscureStrength,range:1...100,label:"涂抹强度").frame(width:80)
                    }
                } else {
                    if document.tool == .text {
                        CaptureChromeButton(symbol: "bold", title: "文字粗体", selected: document.textBold,
                                            targetSize: 24, targetWidth: skin == .glass ? 34 : nil) {
                            document.textBold.toggle()
                        }
                        AnnotationSizeControl(title:"字号",value:$document.fontSize,range:AnnotationDefaults.fontSizeRange,label:"文字字号")
                    } else if document.tool == .number {
                        AnnotationSizeControl(title:"大小",value:$document.numberDiameter,range:AnnotationDefaults.numberDiameterRange,label:"序号大小",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    } else {
                        AnnotationSizeControl(title:"粗细",value:$document.lineWidth,range:AnnotationDefaults.lineWidthRange,sliderStep:0.5,label:"线宽",onAdjustmentEnded:{ document.endLiveAdjustment() })
                    }
                    Divider().frame(height:18)
                    AnnotationColorSwatches(document: document)
                }
            }
            .padding(.horizontal, AppStyle.Space.md).padding(.vertical, AppStyle.Space.sm)
            .modifier(AnnotationOptionsSurface(captureChrome: captureChrome))
        }
    }

}

private struct AnnotationColorSwatches: View {
    @ObservedObject var document: ImageDocument
    @Environment(\.captureToolbarControls) private var palette
    @ViewState private var pressed: Int?
    @ViewState private var hovered: Int?
    @FocusState private var focused: Int?
    private static let colors: [NSColor] = [.systemRed, .systemBlue, .systemGreen, .systemYellow, .white, .black]
    private static let glassCellWidth: CGFloat = 32
    private static let glassSpacing: CGFloat = 2

    var body: some View {
        let glass = palette.skin == .glass
        HStack(spacing: glass ? Self.glassSpacing : 6) {
            ForEach(Self.colors.indices, id: \.self) { index in
                let color = Self.colors[index], selected = document.color == color
                let button = Button { document.color = color } label: {
                    swatch(color, selected: selected, glass: glass)
                }
                Group {
                    if glass {
                        button.buttonStyle(GlassSwatchButtonStyle(hovered: hovered == index && !selected) { down in
                            if down { pressed = index }
                            else if pressed == index { pressed = nil }
                        })
                        .onHover { over in
                            if over { hovered = index }
                            else if hovered == index { hovered = nil }
                        }
                        .focused($focused, equals: index)
                        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                            guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                            let step = key.key == .leftArrow ? -1 : 1
                            let next = (index + step + Self.colors.count) % Self.colors.count
                            focused = next
                            document.color = Self.colors[next]
                            return .handled
                        }
                    } else { button.buttonStyle(.plain) }
                }
                .interactivePointer().accessibilityLabel(color.accessibilityName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            if glass {
                CaptureGlassOptionTrack(selection: Self.colors.firstIndex(of: document.color), pressed: pressed,
                                        count: Self.colors.count, cellExtent: Self.glassCellWidth,
                                        spacing: Self.glassSpacing, lensSize: CGSize(width: 32, height: 20))
            }
        }
    }

    private func swatch(_ color: NSColor, selected: Bool, glass: Bool) -> some View {
        Circle().fill(Color(nsColor: color)).frame(width: 15, height: 15)
            .overlay(Circle().stroke(.gray.opacity(0.3)))
            .overlay {
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(color == .white || color == .systemYellow || color == .systemGreen ? Color.black : .white)
                }
            }
            .padding(3)
            .overlay(Circle().stroke(!glass && selected ? palette.accent : .clear, lineWidth: 1.5))
            .frame(width: glass ? Self.glassCellWidth : nil, height: glass ? 24 : nil)
            .contentShape(Rectangle())
    }
}

private struct GlassSwatchButtonStyle: ButtonStyle {
    let hovered: Bool
    let onPress: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { CaptureGlassOptionFace(selected: false, pressed: false, hovered: hovered && !configuration.isPressed) }
            .onChange(of: configuration.isPressed) { _, down in onPress(down) }
    }
}

private struct AnnotationOptionsSurface: ViewModifier {
    let captureChrome: Bool
    @Environment(\.captureToolbarSkin) private var skin
    @ViewBuilder func body(content: Content) -> some View {
        if captureChrome || skin != .system { content.modifier(CaptureToolbarSurface(isOptionBar: true)) }
        else { content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel)).shadow(color: .black.opacity(0.07), radius: 8, y: 3) }
    }
}
