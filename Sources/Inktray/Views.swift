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

struct IconButton: View {
    let symbol: String, title: String
    var selected = false
    var action: () -> Void
    var body: some View {
        Button(action: action) { InterfaceIcon(symbol: symbol).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton).contentShape(Rectangle()) }
            .buttonStyle(IconButtonStyle(selected: selected))
            .appControlFocus(radius: AppStyle.Radius.control).help(title).accessibilityLabel(title)
    }
}

/// Shared 32 pt icon control: hover lifts the icon and shows a soft
/// background, press deepens it, selection keeps the accent tint. All
/// states differ in both shape fill and icon color, never color alone.
struct IconButtonStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View {
        IconButtonBody(configuration: configuration, selected: selected)
    }
    private struct IconButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isEnabled) private var enabled
        @ViewState private var isHovered = false
        var body: some View {
            let active = enabled && (isHovered || configuration.isPressed)
            configuration.label
                .foregroundStyle(selected ? AppStyle.accent : Color.primary.opacity(active ? 0.95 : 0.75))
                .background(fill, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
                .opacity(enabled ? 1 : 0.35)
                .pointerStyle(enabled ? .link : .default)
                .onToolbarHover { isHovered = $0 }
                .animation(isHovered ? .easeOut(duration: 0.08) : nil, value: isHovered)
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
    @Environment(\.captureToolbarSkin) private var skin
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovering = false
    func body(content: Content) -> some View {
        content
            .pointerStyle(enabled ? .link : .default)
            .background(Color.primary.opacity(enabled && hovering ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: skin == .glass ? AppStyle.Size.iconButton / 2 : AppStyle.Radius.control,
                                             style: .continuous))
            .onToolbarHover { hovering = $0 }
            .animation(hovering ? .easeOut(duration: 0.08) : nil, value: hovering)
    }
}
struct InlineNotice: View {
    @ObservedObject var model: AppModel
    var body: some View {
        if let error = model.error {
            HStack(alignment: .top, spacing: AppStyle.Space.sm) {
                InterfaceIcon(symbol: "exclamationmark.circle", size: AppStyle.Size.iconMedium)
                    .foregroundStyle(.orange)
                Text(error).font(AppStyle.Fonts.compact).textSelection(.enabled)
                Spacer(minLength: AppStyle.Space.xs)
                if model.screenCapturePermissionIssue {
                    VStack(alignment: .trailing, spacing: AppStyle.Space.xs) {
                        Button("打开系统设置") { model.openScreenCaptureSettings() }.interactivePointer()
                        Button("重启当前版本") { model.onScreenCaptureRestartRequested?() }.interactivePointer()
                        Button("定位当前应用") { model.revealCurrentApplication() }.interactivePointer()
                    }
                    .buttonStyle(.plain)
                    .font(AppStyle.Fonts.compact.weight(.medium))
                    .foregroundStyle(AppStyle.accent)
                    .fixedSize()
                }
                IconButton(symbol: "xmark", title: "关闭提示") { model.error = nil }
            }
            .padding(AppStyle.Space.md)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.24), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct TranslationView: View {
    @ObservedObject var model: AppModel
    @ViewState private var expanded = false
    @ViewState private var showsHistory = false
    @ViewState private var sourceFocused = false
    @ViewState private var copiedOutput = false
    private let languages = [("zh-Hans","中文(简体)"),("zh-Hant","中文(繁体)"),("en","英语"),("ja","日语"),("ko","韩语"),("fr","法语"),("de","德语")]
    private var canTranslate: Bool { model.translationReady && !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.isBusy && !model.mediaActive }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            InlineNotice(model: model)
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.bottom, AppStyle.Space.sm)
            TranslationSpeechNotice(speech: model.speech)
                .padding(.horizontal, AppStyle.Space.lg)
            if model.showSourceImage, let document = model.document {
                HStack(spacing: AppStyle.Space.sm) {
                    if let image = document.flattened() {
                        Image(nsImage: NSImage(cgImage: image, size: document.size)).resizable().scaledToFit()
                            .frame(width: 48, height: AppStyle.Size.control)
                            .clipShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous))
                    }
                    Text("截图原文").font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
                    Spacer()
                    AppToolbarActionButton(title: "重新识别", symbol: "refresh") { model.recognize() }
                        .disabled(model.isBusy)
                    IconButton(symbol: "xmark", title: "收起原图") { model.showSourceImage = false }
                }
                .padding(.horizontal, AppStyle.Space.md)
                .padding(.vertical, AppStyle.Space.xs)
                .appPanelSurface(.card)
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.bottom, AppStyle.Space.sm)
            }
            ViewThatFits(in: .vertical) {
                translationPanels
                ScrollView { translationPanels }
            }
            footer
                .padding(.horizontal, AppStyle.Space.lg)
                .padding(.vertical, AppStyle.Space.md)
        }
        .background(AppStyle.canvas)
        .modifier(KeyboardFocusPresentation())
        .sheet(isPresented: $showsHistory) {
            TranslationHistoryView(model: model) { code in
                languages.first(where: { $0.0 == code })?.1 ?? (code == "auto" ? "自动检测" : code)
            }
        }
        .onChange(of: model.translationDomain) { model.translationInputsChanged() }
        .onChange(of: model.translatedText) { copiedOutput = false }
        .onDisappear { model.speech.stop() }
    }

    private var topBar: some View {
        HStack(spacing: AppStyle.Space.xs) {
            HStack(spacing: AppStyle.Space.xs) {
                languageMenu(value: $model.sourceLanguage, source: true)
                IconButton(symbol: "arrow.left.arrow.right", title: "交换语言") { model.swapLanguages() }
                    .disabled(model.sourceLanguage == "auto")
                languageMenu(value: $model.targetLanguage, source: false)
            }
            Spacer(minLength: AppStyle.Space.md)
                .frame(height: AppStyle.Size.header)
                .overlay { TranslationWindowDragArea() }
            IconButton(symbol: "history", title: "翻译记录") { showsHistory = true }
                .keyboardShortcut("H", modifiers: [.command, .shift])
                .accessibilityIdentifier("translation-history")
            IconButton(symbol: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       title: "切换对照布局", selected: expanded) { expanded.toggle() }
            IconButton(symbol: model.translationPinned ? "pin.fill" : "pin",
                       title: "窗口置顶", selected: model.translationPinned) { model.translationPinned.toggle() }
            Menu {
                Button("打开图片") { model.openImage() }
                if model.settings.translation.mode == .localService {
                    Picker("翻译领域", selection: $model.translationDomain) {
                        ForEach(["通用领域", "技术文档", "日常交流"], id: \.self) { Text($0).tag($0) }
                    }
                }
                Divider()
                Button("翻译设置") { model.openSettings(.translation) }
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
        .padding(.leading, 80)
        .padding(.trailing, AppStyle.Space.lg)
        .frame(height: AppStyle.Size.header)
        .padding(.bottom, AppStyle.Space.sm)
    }

    @ViewBuilder private var translationPanels: some View {
        if expanded {
            HStack(spacing: AppStyle.Space.md) { inputPanel; outputPanel }
                .padding(.horizontal, AppStyle.Space.lg)
        } else {
            VStack(spacing: AppStyle.Space.md) {
                inputPanel
                if !model.translatedText.isEmpty || model.isBusy { outputPanel }
            }
            .padding(.horizontal, AppStyle.Space.lg)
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
        .frame(width: source ? 136 : 168)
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
            HStack(spacing: AppStyle.Space.sm) {
                panelTitle("原文")
                Spacer()
                if !model.sourceText.isEmpty {
                    Text("\(model.sourceText.count) 字")
                        .font(AppStyle.Fonts.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.horizontal, AppStyle.Space.lg)
            .padding(.top, AppStyle.Space.xs)
            TranslationTextArea(text: $model.sourceText, placeholder: "输入或粘贴文字",
                                onFocusChange: { sourceFocused = $0 })
                .frame(minHeight: !expanded && model.translatedText.isEmpty && !model.isBusy ? 128 : 48)
            if !model.sourceText.isEmpty {
                TranslationReadingFooter(speech: model.speech, settings: $model.settings.speech,
                                         text: model.sourceText, language: model.sourceLanguage, target: .source,
                                         onClear: { model.sourceText = ""; model.showSourceImage = false },
                                         onSettingsChanged: { model.saveSettings() })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appPanelSurface(.editable, focused: sourceFocused)
    }

    private var outputPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppStyle.Space.xs) {
                panelTitle("译文")
                Spacer()
                if !model.translatedText.isEmpty {
                    if copiedOutput {
                        Text("已复制")
                            .font(AppStyle.Fonts.caption)
                            .foregroundStyle(.secondary)
                    }
                    IconButton(symbol: copiedOutput ? "checkmark" : "document.on.document", title: "复制译文") {
                        if model.copyText(model.translatedText) { copiedOutput = true }
                    }
                }
            }
            .frame(height: AppStyle.Size.iconButton)
            .padding(.leading, AppStyle.Space.lg)
            .padding(.trailing, AppStyle.Space.sm)
            .padding(.top, AppStyle.Space.xs)
            if model.isBusy {
                HStack(spacing: AppStyle.Space.sm) {
                    ProgressView().controlSize(.small)
                    Text(model.status).font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
                    Spacer()
                    AppToolbarActionButton(title: "取消", symbol: "xmark") { model.cancelTask() }
                }
                .padding(AppStyle.Space.lg)
                Spacer()
            } else {
                TranslationTextArea(text: .constant(model.translatedText), placeholder: "译文将显示在这里",
                                    editable: false, accessibilityLabel: "译文")
                    .frame(minHeight: 48)
                if !model.translatedText.isEmpty {
                    TranslationReadingFooter(speech: model.speech, settings: $model.settings.speech,
                                             text: model.translatedText, language: model.effectiveTargetLanguage, target: .translation,
                                             onSettingsChanged: { model.saveSettings() })
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: model.translatedText.isEmpty ? 112 : nil, maxHeight: .infinity, alignment: .topLeading)
        .appPanelSurface(.recessed)
    }

    private func panelTitle(_ title: String) -> some View {
        Text(title)
            .font(AppStyle.Fonts.section)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: AppStyle.Space.sm) {
            AppToolbarActionButton(title: "截图取字", symbol: "ocr") {
                model.captureRegion(intent: .ocr, ocrDestination: .translation)
            }
            .disabled(model.isCapturing || model.isBusy)
            AppToolbarActionButton(title: "截图翻译", symbol: "translate") {
                model.captureRegion(intent: .translate, ocrDestination: .translation)
            }
            .disabled(model.isCapturing || model.isBusy)
            Spacer(minLength: AppStyle.Space.sm)
            if !model.translationReady {
                AppToolbarActionButton(title: "配置翻译引擎", symbol: "settings") {
                    model.openSettings(.translation)
                }
            }
            AppPrimaryCapsuleButton(title: "翻译", shortcutHint: "⌘↩") {
                model.translate()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canTranslate)
        }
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
                VStack(spacing: CaptureChromeLayout.gap) {
                    CaptureAnnotationOptionsView(document: document)
                    CaptureToolbar(skin: model.settings.captureToolbarSkin, placement: .editor) {
                        MarkTools(document:document)
                        CaptureToolbarDivider()
                        CaptureChromeButton(symbol:"text.viewfinder",title:"识别文字") { model.recognize() }.disabled(model.isBusy)
                        CaptureChromeButton(symbol:"character.bubble",title:"截图翻译") { model.recognize(thenTranslate:true) }.disabled(model.isBusy)
                        CaptureChromeButton(symbol:"square.and.arrow.down",title:"保存图片") { model.saveImage() }
                        CaptureChromeButton(symbol:"document.on.document",title:"复制图片") { model.copyImage() }
                    }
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
struct MarkTools: View {
    @ObservedObject var document: ImageDocument
    var includeCrop = true
    var showsToolSelection = true
    @Environment(\.captureToolbarSkin) private var skin

    private static let drawingItems = CaptureMainToolbarItem.annotationItems.filter { $0.markTool != nil }

    var body: some View {
        Group {
            if skin == .glass {
                CaptureGlassToolRow(items: Self.drawingItems, cellWidth: 39, scale: 1,
                                    selected: !showsToolSelection ? nil : document.tool == .ellipse ? .shape : Self.drawingItems.first { $0.markTool == document.tool },
                                    ellipse: document.tool == .ellipse,
                                    choose: { item in
                                        if item == .shape && document.tool == .ellipse { return }
                                        if let tool = item.markTool { document.tool = tool }
                                    }, chooseShape: { document.tool = $0 })
                    .coordinateSpace(name: "capture-glass-bar")
                    .padding(.horizontal, CaptureChromeLayout.gap)
            } else {
                ForEach(Self.drawingItems) { CaptureAnnotationButton(document: document, item: $0, showsToolSelection: showsToolSelection) }
            }
            if includeCrop {
                CaptureChromeButton(symbol: MarkTool.crop.symbol, title: MarkTool.crop.title,
                                    role: .tool(active: document.tool == .crop)) { document.tool = .crop }
            }
            CaptureToolbarDivider()
            CaptureAnnotationButton(document: document, item: .undo)
            CaptureAnnotationButton(document: document, item: .redo)
        }
    }
}
struct AnnotationOptions: View {
    @ObservedObject var document: ImageDocument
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
                        CaptureChromeButton(symbol: "bold", title: "文字粗体", role: .toggle(on: document.textBold),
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
            .modifier(CaptureToolbarSurface(isOptionBar: true))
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
                        .onToolbarHover { over in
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
