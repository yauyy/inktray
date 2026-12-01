import AppKit
import SwiftUI

/// All coordinates are local to the flipped capture view, never screen pixels.
enum CaptureChromeLayout {
    static let gap: CGFloat = 6
    static let selectionGap: CGFloat = 10
    static let margin: CGFloat = 8
    static let toolbarSize = toolbarSize(configuration: CaptureToolbarConfiguration())
    static let optionsSize = CGSize(width: 660, height: 44)
    static let sideSize = sideSize(configuration: CaptureToolbarConfiguration())
    static let radiusSize = CGSize(width: 190, height: 44)
    static let sideButtonSize: CGFloat = 32
    static let sideButtonCount = 4

    static func toolbarSize(configuration: CaptureToolbarConfiguration) -> CGSize {
        let items = configuration.visibleMainItems
        // Fixed 16 pt drag handle, 32 pt More button, 8 pt horizontal padding.
        let contentWidth = items.reduce(CGFloat(0)) { $0 + ($1 == .shape ? 42 : 32) }
        return CGSize(width: 16 + contentWidth + 32 + 16 + CGFloat(items.count + 1) * 2, height: 48)
    }

    static func sideSize(configuration: CaptureToolbarConfiguration) -> CGSize {
        let count = configuration.visibleSideItems.count
        guard count > 0 else { return .zero }
        return CGSize(width: 42, height: CGFloat(count) * sideButtonSize + CGFloat(count - 1) * gap + 20)
    }

    static func radiusButtonCenterY(side: CGRect, radiusIndex: Int = 0, itemCount: Int = sideButtonCount) -> CGFloat {
        let count = max(1, itemCount)
        let contentHeight = CGFloat(count) * sideButtonSize + CGFloat(count - 1) * gap
        return side.minY + (side.height - contentHeight) / 2 + sideButtonSize / 2 + CGFloat(radiusIndex) * (sideButtonSize + gap)
    }

    static func sideItem(at point: CGPoint, in side: CGRect, items: [CaptureSideToolbarItem]) -> CaptureSideToolbarItem? {
        let half = sideButtonSize / 2
        guard side.contains(point) else { return nil }
        return items.enumerated().first { index, _ in
            let centerY = radiusButtonCenterY(side: side, radiusIndex: index, itemCount: items.count)
            return CGRect(x: side.midX - half, y: centerY - half,
                          width: sideButtonSize, height: sideButtonSize).contains(point)
        }?.element
    }

    static func radius(side: CGRect, bounds: CGRect, radiusIndex: Int = 0, itemCount: Int = sideButtonCount) -> CGRect {
        let right = side.maxX + gap
        let x = right + radiusSize.width <= bounds.maxX - margin ? right : side.minX - gap - radiusSize.width
        return clamped(CGRect(x: x, y: radiusButtonCenterY(side: side, radiusIndex: radiusIndex, itemCount: itemCount) - radiusSize.height / 2,
                              width: radiusSize.width, height: radiusSize.height), in: bounds)
    }

    static func clamped(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let size = CGSize(width: min(rect.width, area.width), height: min(rect.height, area.height))
        return CGRect(x: min(max(area.minX, rect.minX), area.maxX - size.width),
                      y: min(max(area.minY, rect.minY), area.maxY - size.height), width: size.width, height: size.height)
    }

    static func toolbar(selection: CGRect, bounds: CGRect, manualOrigin: CGPoint?, configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration()) -> CGRect {
        let size = toolbarSize(configuration: configuration)
        if let manualOrigin { return clamped(CGRect(origin: manualOrigin, size: size), in: bounds) }
        let below = selection.maxY + selectionGap
        let y: CGFloat
        if below + size.height <= bounds.maxY - margin { y = below }
        else if selection.minY - selectionGap - size.height >= bounds.minY + margin { y = selection.minY - selectionGap - size.height }
        else { y = selection.maxY - selectionGap - size.height }
        return clamped(CGRect(x: selection.maxX - size.width, y: y, width: size.width, height: size.height), in: bounds)
    }

    static func options(toolbar: CGRect, selection: CGRect, bounds: CGRect) -> CGRect {
        let preferAbove = toolbar.maxY <= selection.minY
        let below = toolbar.maxY + gap
        let above = toolbar.minY - gap - optionsSize.height
        let y = preferAbove && above >= bounds.minY + margin ? above :
            (below + optionsSize.height <= bounds.maxY - margin ? below : above)
        return clamped(CGRect(x: toolbar.maxX - optionsSize.width, y: y, width: optionsSize.width, height: optionsSize.height), in: bounds)
    }

    /// The side column belongs to the selection, not to the main/options rows.
    /// In particular, a short selection must never push it below those rows.
    static func side(selection: CGRect, bounds: CGRect, avoiding _: [CGRect] = [], configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration()) -> CGRect {
        let sideSize = sideSize(configuration: configuration)
        guard sideSize != .zero else { return .zero }
        let right = selection.maxX + gap
        let x = right + sideSize.width <= bounds.maxX - margin ? right :
            (selection.minX - gap - sideSize.width >= bounds.minX + margin ? selection.minX - gap - sideSize.width : selection.maxX - gap - sideSize.width)
        return clamped(CGRect(x: x, y: selection.minY, width: sideSize.width, height: sideSize.height), in: bounds)
    }

    struct Frames {
        let toolbar: CGRect
        let options: CGRect
        let side: CGRect
        let radius: CGRect
    }

    /// Reserve both transient panels even when hidden. Choosing another tool or
    /// opening the radius slider cannot move a control under the pointer.
    static func arrange(selection: CGRect, bounds: CGRect, manualOrigin: CGPoint?, showsSide: Bool = true,
                        showsMain: Bool = true, configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration()) -> Frames {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let sideItems = configuration.visibleSideItems
        let anchoredSide = showsSide && !sideItems.isEmpty ? side(selection: selection, bounds: bounds, configuration: configuration) : .zero
        let radiusIndex = sideItems.firstIndex(of: .radius)
        let anchoredRadius = !anchoredSide.isEmpty && radiusIndex != nil ?
            radius(side: anchoredSide, bounds: bounds, radiusIndex: radiusIndex!, itemCount: sideItems.count) : .zero
        guard showsMain else { return Frames(toolbar: .zero, options: .zero, side: anchoredSide, radius: anchoredRadius) }
        // A hidden side column reserves no space for itself or its radius panel.
        let obstacles = [anchoredSide, anchoredRadius].filter { !$0.isEmpty }
        let preferred = toolbar(selection: selection, bounds: bounds, manualOrigin: manualOrigin, configuration: configuration)
        let width = preferred.width, height = preferred.height
        let optionWidth = min(optionsSize.width, area.width)
        let optionHeight = min(optionsSize.height, area.height)
        let xs = [preferred.minX, area.minX, area.maxX - width] +
            obstacles.flatMap { [$0.minX - gap - width, $0.maxX + gap] }
        let ys = [preferred.minY, selection.maxY + selectionGap,
                  selection.minY - selectionGap - height, area.minY, area.maxY - height] +
            obstacles.flatMap { [$0.maxY + gap, $0.minY - gap - height] }
        var best: Frames?
        var bestMainDistance = CGFloat.greatestFiniteMagnitude
        var bestOptionDistance = CGFloat.greatestFiniteMagnitude
        for x in xs { for y in ys {
            let main = clamped(CGRect(x: x, y: y, width: width, height: height), in: bounds)
            guard obstacles.allSatisfy({ separated(main, $0) }) else { continue }
            let preferredOptions = options(toolbar: main, selection: selection, bounds: bounds)
            let optionXs = [main.maxX - optionWidth, main.minX, area.minX, area.maxX - optionWidth] +
                obstacles.flatMap { [$0.minX - gap - optionWidth, $0.maxX + gap] }
            let optionYs = [preferredOptions.minY, main.maxY + gap, main.minY - gap - optionHeight]
            for optionX in optionXs { for optionY in optionYs {
                // Only clamp horizontally: vertical clamping could cover the
                // main row at the bottom of a display.
                let ox = min(max(area.minX, optionX), area.maxX - optionWidth)
                let option = CGRect(x: ox, y: optionY, width: optionWidth, height: optionHeight)
                guard area.contains(option), separated(option, main),
                      obstacles.allSatisfy({ separated(option, $0) }) else { continue }
                let mainDistance = hypot(main.minX - preferred.minX, main.minY - preferred.minY)
                let optionDistance = hypot(option.minX - preferredOptions.minX, option.minY - preferredOptions.minY)
                if mainDistance < bestMainDistance - 0.01 ||
                    (abs(mainDistance - bestMainDistance) <= 0.01 && optionDistance < bestOptionDistance) {
                    best = Frames(toolbar: main, options: option, side: anchoredSide, radius: anchoredRadius)
                    bestMainDistance = mainDistance; bestOptionDistance = optionDistance
                }
            } }
        } }
        // macOS desktop sizes have room for this arrangement. Keep all controls
        // clamped for an unusually short virtual display that cannot fit them.
        return best ?? Frames(toolbar: preferred,
                              options: options(toolbar: preferred, selection: selection, bounds: bounds),
                              side: anchoredSide, radius: anchoredRadius)
    }

    private static func separated(_ first: CGRect, _ second: CGRect) -> Bool {
        first.maxX + gap <= second.minX || second.maxX + gap <= first.minX ||
        first.maxY + gap <= second.minY || second.maxY + gap <= first.minY
    }

}

struct CaptureToolbarSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var cornerRadius: CGFloat = 11

    func body(content: Content) -> some View {
        let dark = colorScheme == .dark
        let background = dark ? Color(red: 0.18, green: 0.18, blue: 0.19)
                              : Color(red: 0.93, green: 0.93, blue: 0.94)
        let border = dark ? Color(red: 0.28, green: 0.28, blue: 0.29)
                          : Color(red: 0.85, green: 0.85, blue: 0.86)
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return content
            .background(background, in: shape)
            .overlay { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
            .tint(AppStyle.accent)
    }
}

struct CaptureToolbarMenu<Items: View, MenuLabel: View>: View {
    let title: String
    var indicator: Visibility = .hidden
    @ViewBuilder let items: Items
    @ViewBuilder let label: MenuLabel

    var body: some View {
        Menu { items } label: { label }
            .menuStyle(.borderlessButton)
            .menuIndicator(indicator)
            .fixedSize()
            .tint(Color.primary.opacity(0.75))
            .modifier(IconHoverBackground())
            .help(title)
            .accessibilityLabel(title)
    }
}

struct CaptureToolbarMenuIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let symbol: String
    var size: CGFloat = 18

    var body: some View {
        // The native borderless menu captures its label as an AppKit image.
        let color = (colorScheme == .dark ? NSColor.white : .black).withAlphaComponent(0.75)
        Image(nsImage: InterfaceIcons.image(symbol: symbol, size: size, color: color))
    }
}

extension CaptureMainToolbarItem {
    static let annotationItems: [Self] = [.select, .shape, .pen, .arrow, .text, .number, .obscure, .undo, .redo]

    var markTool: MarkTool? {
        switch self {
        case .select: .select; case .shape: .rectangle; case .pen: .pen; case .arrow: .arrow
        case .text: .text; case .number: .number; case .obscure: .mosaic
        default: nil
        }
    }

    @MainActor func available(in document: ImageDocument) -> Bool {
        switch self {
        case .undo: document.canUndo || document.commitPendingText != nil
        case .redo: document.canRedo
        default: true
        }
    }
}

struct CaptureAnnotationButton: View {
    @ObservedObject var document: ImageDocument
    let item: CaptureMainToolbarItem
    var showsToolSelection = true
    var onAnnotationToolSelected: () -> Void = {}

    var body: some View {
        if item == .shape {
            HStack(spacing: -2) {
                IconButton(symbol: document.tool == .ellipse ? "circle" : "rectangle", title: "形状",
                           selected: showsToolSelection && [.rectangle, .ellipse].contains(document.tool)) {
                    selectShape(document.tool == .ellipse ? .ellipse : .rectangle)
                }
                CaptureToolbarMenu(title: "选择形状") {
                    Button("矩形") { selectShape(.rectangle) }
                    Button("椭圆") { selectShape(.ellipse) }
                } label: {
                    CaptureToolbarMenuIcon(symbol: "chevron.down", size: 12)
                        .frame(width: 12, height: 28).contentShape(Rectangle())
                }
            }.frame(width: 42)
        } else {
            IconButton(symbol: item.symbol, title: item.title, selected: showsToolSelection && item.markTool == document.tool) {
                onAnnotationToolSelected()
                if let tool = item.markTool { document.tool = tool }
                else if item == .undo { document.undo() }
                else if item == .redo { document.redo() }
            }.disabled(!item.available(in: document))
        }
    }

    private func selectShape(_ tool: MarkTool) {
        onAnnotationToolSelected()
        document.tool = tool
    }
}

@MainActor struct CaptureToolbarView: View {
    @ObservedObject var document: ImageDocument
    let primary: CaptureAction
    let onAction: (CaptureAction) -> Void
    let onCancel: () -> Void
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    var onResetPosition: () -> Void = {}
    /// More keeps secondary actions reachable regardless of column visibility.
    var onRefresh: (() -> Void)? = nil
    var onRadiusPreset: ((CGFloat) -> Void)? = nil
    var onCopyTranslation: (() -> Void)? = nil
    var onOpenTranslationWindow: (() -> Void)? = nil
    var onColorPicker: () -> Void = {}
    var onAnnotationToolSelected: () -> Void = {}
    @ObservedObject var presentation = CapturePresentation()
    var configuration = CaptureToolbarConfiguration()
    var body: some View {
        HStack(spacing: 2) {
            CaptureDragHandle(onDrag: onDrag, onReset: onResetPosition).frame(width: 16, height: 32)
            ForEach(configuration.visibleMainItems) { item in
                if CaptureMainToolbarItem.annotationItems.contains(item) {
                    CaptureAnnotationButton(document: document, item: item,
                                            showsToolSelection: !presentation.isColorPicking,
                                            onAnnotationToolSelected: onAnnotationToolSelected)
                } else {
                    let isActive = item == .colorPicker && presentation.isColorPicking
                    IconButton(symbol: item.symbol, title: isActive ? "取消取色" : item.title, selected: isActive) {
                        perform(item)
                    }
                }
            }
            CaptureToolbarMenu(title: "更多操作") {
                ForEach(configuration.normalized.mainItems.filter { configuration.hiddenMainItems.contains($0) }) { item in
                    if item == .shape {
                        Menu(item.title) {
                            Button("矩形") { onAnnotationToolSelected(); document.tool = .rectangle }
                            Button("椭圆") { onAnnotationToolSelected(); document.tool = .ellipse }
                        }
                    } else {
                        Button { perform(item) } label: {
                            Label {
                                Text(item == .colorPicker && presentation.isColorPicking ? "取消取色" : item.title)
                            } icon: { Image(nsImage: InterfaceIcons.image(symbol: item.symbol)) }
                        }
                            .disabled(!item.available(in: document))
                    }
                }
                if !configuration.hiddenMainItems.isEmpty { Divider() }
                Button("文字识别") { onAction(.ocr) }
                Button(presentation.hasTranslationOverlay ? (presentation.isTranslationOverlayVisible ? "隐藏原位译文" : "显示原位译文") : "截图翻译") { onAction(.translate) }
                if presentation.hasTranslationOverlay {
                    if let onCopyTranslation { Button("复制译文") { onCopyTranslation() } }
                    if let onOpenTranslationWindow { Button("在翻译窗口中打开") { onOpenTranslationWindow() } }
                }
                if let onRefresh { Button("刷新截图") { onRefresh() } }
                if let onRadiusPreset {
                    Menu("截图圆角") {
                        ForEach([0, 8, 16, 24, 32, 48, 64, 80], id: \.self) { radius in
                            Button(radius == 0 ? "无圆角" : "\(radius) pt") { onRadiusPreset(CGFloat(radius)) }
                        }
                    }
                }
                Button("在编辑窗口中打开（合并标注）") { onAction(.edit) }
                Button("工具栏归位") { onResetPosition() }
            } label: {
                CaptureToolbarMenuIcon(symbol: "ellipsis")
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }
            .frame(width: 32)
        }
        .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CaptureToolbarSurface())
    }

    private func perform(_ item: CaptureMainToolbarItem) {
        if CaptureMainToolbarItem.annotationItems.contains(item) { onAnnotationToolSelected() }
        if let tool = item.markTool { document.tool = tool; return }
        switch item {
        case .undo: document.undo(); case .redo: document.redo()
        case .pin: onAction(.pin); case .save: onAction(.save); case .copy: onAction(.copy); case .cancel: onCancel()
        case .scrollCapture: onAction(.scrollCapture); case .recording: onAction(.recording)
        case .colorPicker: onColorPicker()
        default: break
        }
    }
}

struct CaptureAnnotationOptionsView: View {
    @ObservedObject var document: ImageDocument
    var body: some View { AnnotationOptions(document: document, captureChrome: true).fixedSize() }
}

struct CaptureSideToolbar: View {
    @ObservedObject var presentation: CapturePresentation
    let onAction: (CaptureAction) -> Void
    let onRefresh: () -> Void
    var configuration = CaptureToolbarConfiguration()
    var body: some View {
        VStack(spacing: CaptureChromeLayout.gap) {
            ForEach(configuration.visibleSideItems) { item in
                switch item {
                case .radius:
                    IconButton(symbol: item.symbol, title: item.title,
                               selected: presentation.isRadiusPopoverPresented, hovered: presentation.hoveredSideItem == item) {
                        presentation.isRadiusPopoverPresented.toggle()
                    }.disabled(presentation.isRefreshing)
                case .ocr:
                    IconButton(symbol: item.symbol, title: item.title, hovered: presentation.hoveredSideItem == item) { onAction(.ocr) }
                case .translate:
                    IconButton(
                        symbol: item.symbol,
                        title: presentation.isTranslating ? "正在原位翻译…" : (presentation.hasTranslationOverlay ? (presentation.isTranslationOverlayVisible ? "隐藏译文（显示原文）" : "显示原位译文") : item.title),
                        selected: presentation.isTranslationOverlayVisible || presentation.isTranslating,
                        hovered: presentation.hoveredSideItem == item
                    ) { onAction(.translate) }
                    .disabled(presentation.isRefreshing || presentation.isTranslating)
                case .refresh:
                    IconButton(symbol: item.symbol, title: presentation.isRefreshing ? "正在刷新截图" : item.title,
                               hovered: presentation.hoveredSideItem == item) {
                        presentation.isRadiusPopoverPresented = false
                        onRefresh()
                    }.disabled(presentation.isRefreshing)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(CaptureToolbarSurface())
    }
}

@MainActor final class CaptureSideToolbarHost: NSHostingView<CaptureSideToolbar> {
    private var hoverTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: bounds, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        setHoveredItem(NSEvent.pressedMouseButtons == 0 ? item(at: event.locationInWindow) : nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover()
    }

    func clearHover() { setHoveredItem(nil) }

    func validateHover() {
        guard let hovered = rootView.presentation.hoveredSideItem else { return }
        if window.flatMap({ item(at: $0.mouseLocationOutsideOfEventStream) }) != hovered || NSEvent.pressedMouseButtons != 0 {
            clearHover()
        }
    }

    private func item(at windowPoint: CGPoint) -> CaptureSideToolbarItem? {
        guard !isHiddenOrHasHiddenAncestor else { return nil }
        let local = convert(windowPoint, from: nil)
        let point = CGPoint(x: local.x - bounds.minX, y: isFlipped ? local.y - bounds.minY : bounds.maxY - local.y)
        return CaptureChromeLayout.sideItem(at: point, in: CGRect(origin: .zero, size: bounds.size),
                                            items: rootView.configuration.visibleSideItems)
    }

    private func setHoveredItem(_ item: CaptureSideToolbarItem?) {
        let presentation = rootView.presentation
        if presentation.hoveredSideItem != item { presentation.hoveredSideItem = item }
    }
}

/// Hosted inside the capture window so screen-saver window ordering cannot intercept its input.
struct CaptureRadiusOptionsView: View {
    @ObservedObject var presentation: CapturePresentation
    private var roundedRadius: Binding<CGFloat> {
        Binding(get: { presentation.cornerRadius },
                set: { presentation.cornerRadius = min(80, max(0, $0.rounded())) })
    }
    var body: some View {
        ControlSlider(value: roundedRadius, range: 0...80, label: "截图圆角半径")
            .padding(.horizontal, 12).frame(width: CaptureChromeLayout.radiusSize.width, height: CaptureChromeLayout.radiusSize.height)
            .modifier(CaptureToolbarSurface(cornerRadius: 10))
            .onExitCommand { presentation.isRadiusPopoverPresented = false }
    }
}

struct CaptureDragHandle: NSViewRepresentable {
    let onDrag: (CGPoint, Bool) -> Void
    let onReset: () -> Void
    func makeNSView(context: Context) -> CaptureDragHandleView {
        let view = CaptureDragHandleView(); view.onDrag = onDrag; view.onReset = onReset; return view
    }
    func updateNSView(_ view: CaptureDragHandleView, context: Context) { view.onDrag = onDrag; view.onReset = onReset }
}

@MainActor final class CaptureDragHandleView: NSView {
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    var onReset: () -> Void = {}
    private var anchor = CGPoint.zero
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        setAccessibilityLabel("拖动工具栏"); toolTip = "拖动调整工具栏位置，双击归位"
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.5).setFill()
        for x in [bounds.midX - 2, bounds.midX + 2] {
            for y in [bounds.midY - 5, bounds.midY, bounds.midY + 5] { NSBezierPath(ovalIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)).fill() }
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onReset(); return }
        anchor = screenLocation(of: event); onDrag(.zero, true); NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        let p = screenLocation(of: event)
        onDrag(CGPoint(x: p.x - anchor.x, y: anchor.y - p.y), false)
    }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set() }
    private func screenLocation(of event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
}
