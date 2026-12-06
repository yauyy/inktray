import AppKit
import SwiftUI

private typealias ScrollToolbarState<Value> = SwiftUI.State<Value>

/// The live controls stay a single row. Less frequent settings and explanations
/// open beside their source button instead of enlarging the capture surface.
struct ScrollCaptureToolbar: View {
    @ObservedObject var session: ScrollCaptureSession
    @ScrollToolbarState private var pendingAxis: ScrollCaptureAxis?

    private var ready: Bool { session.phase == .ready }
    private var collecting: Bool { session.phase == .capturing || session.phase == .paused }
    private var configuring: Bool { ready || collecting }
    private var canCrop: Bool { collecting && session.currentFrameMatched && session.snapshot != nil && !session.isBusy }
    private var rangeDimensions: String {
        let size = session.region.pixelSize
        return "\(max(0, Int(size.width) - session.insets.left - session.insets.right)) × \(max(0, Int(size.height) - session.insets.top - session.insets.bottom))"
    }

    var body: some View {
        CaptureFloatingToolbar(skin: session.toolbarSkin, spacing: AppStyle.Space.xs) {
            ScrollToolbarDragHandle { session.dragToolbar($0, beginning: $1) }
                .frame(width: 14, height: 32)
            moveAndPreviewControl
            directionButton
            Divider().frame(height: 22).padding(.horizontal, 2)
            SettingsTabs(title: "长截图方向", selection: axisBinding,
                         options: ScrollCaptureAxis.allCases.map { SettingsTab(value: $0, title: $0.title) }, compact: true)
                .frame(width: 90).disabled(!configuring)
            autoScrollButton
            cropButton
            playbackButton
            CaptureChromeButton(symbol: "pencil", title: "编辑长截图 (E)") { session.requestFinish(action: .edit) }
                .disabled(!collecting)
            CaptureChromeButton(symbol: "pin", title: "贴图 (⌘T)") { session.requestFinish(action: .pin) }
                .disabled(!collecting)
            CaptureChromeButton(symbol: "square.and.arrow.down", title: "保存长截图 (⌘S)") { session.requestFinish(action: .save) }
                .disabled(!collecting)
            CaptureChromeButton(symbol: "document.on.document", title: "复制长截图并关闭 (⌘C)", selected: true) { session.requestFinish(action: .copy) }
                .disabled(!collecting)
            CaptureChromeButton(symbol: "xmark", title: "取消长截图 (Esc)") { session.cancel() }
        }
        .confirmationDialog("切换方向将重新开始当前长图", isPresented: overlayBinding(.axis), titleVisibility: .visible) {
            Button("切换并重新开始", role: .destructive) {
                if let pendingAxis { session.setAxis(pendingAxis) }
                pendingAxis = nil
            }
            Button("保留当前方向", role: .cancel) { pendingAxis = nil }
        }
    }

    private func overlayBinding(_ overlay: ScrollCaptureSession.Overlay) -> Binding<Bool> {
        Binding(get: { session.presentedOverlay == overlay }, set: { session.setOverlay(overlay, isPresented: $0) })
    }

    private var moveAndPreviewControl: some View {
        ScrollSelectionMoveButton(
            text: rangeDimensions,
            axis: session.axis,
            isReady: ready,
            isDragging: session.isDraggingSelectionFrame,
            previewVisible: session.showPreview,
            onClick: { session.togglePreview() },
            onDrag: { delta, beginning in session.dragSelectionFrame(delta, beginning: beginning) },
            onDragEnd: { session.endDragSelectionFrame() }
        )
        .frame(width: 114, height: 32)
        .disabled(session.phase == .starting || session.phase == .finishing)
        .help("范围 \(rangeDimensions) px · 已拼接 \(session.dimensions)。点击\(session.showPreview ? "隐藏" : "显示")预览；按住拖动可\(ready ? "自由移动截图框" : session.axis == .vertical ? "上下扫动补全长图" : "左右扫动补全长图")。")
    }

    private var axisBinding: Binding<ScrollCaptureAxis> {
        Binding(get: { session.axis }, set: { value in
            guard value != session.axis else { return }
            if (session.snapshot?.segmentCount ?? 0) > 1 {
                pendingAxis = value; session.setOverlay(.axis, isPresented: true)
            } else { session.setAxis(value) }
        })
    }

    private var directionTitle: String {
        session.axis == .vertical ? (session.scrollDirection > 0 ? "向下" : "向上") : (session.scrollDirection > 0 ? "向右" : "向左")
    }

    private var directionRotation: Double {
        if session.axis == .vertical { return session.scrollDirection > 0 ? 180 : 0 }
        return session.scrollDirection > 0 ? 90 : -90
    }

    private var directionButton: some View {
        CaptureSkinGlyph(symbol: "arrow.up", size: AppStyle.Size.icon).rotationEffect(.degrees(directionRotation))
            .frame(width: 24, height: 32)
            .foregroundStyle(.secondary)
            .help("当前滚动方向：\(directionTitle)")
            .accessibilityLabel("当前长截图滚动方向").accessibilityValue(directionTitle)
    }

    private var autoScrollButton: some View {
        CaptureChromeButton(
            symbol: "auto-scroll",
            title: session.autoScrolling ? "停止自动滚动 (A)" : "自动滚动 (A)",
            selected: session.autoScrolling
        ) { session.toggleAutoScroll() }
        .modifier(ScrollCapturePopup(title: "自动滚动需要辅助功能权限", skin: session.toolbarSkin, isPresented: overlayBinding(.autoScrollPermission)) {
            autoScrollPermissionPopover
        })
        .disabled(!configuring)
    }

    private var cropButton: some View {
        CaptureChromeButton(symbol: "crop", title: "裁剪长截图 (J / K)", selected: session.presentedOverlay == .crop) {
            session.toggleOverlay(.crop)
        }
        .modifier(ScrollCapturePopup(title: "裁剪长截图", skin: session.toolbarSkin, isPresented: overlayBinding(.crop)) { cropOptions })
        .disabled(session.phase == .starting || session.phase == .finishing)
    }

    @ViewBuilder private var playbackButton: some View {
        if session.phase == .starting || session.phase == .finishing {
            ProgressView().controlSize(.small).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                .help(session.phase == .starting ? "正在准备长截图" : "正在生成长截图")
                .accessibilityLabel(session.phase == .starting ? "正在准备长截图" : "正在生成长截图")
        } else {
            CaptureChromeButton(symbol: session.phase == .capturing ? "pause.fill" : "play.fill",
                          title: ready ? "开始长截图 (L)" : session.phase == .capturing ? "暂停长截图 (L)" : "继续长截图 (L)",
                          selected: session.phase == .capturing) {
                if ready { session.start() } else { session.pauseOrResume() }
            }.disabled(!configuring)
        }
    }

    private var autoScrollPermissionPopover: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            Text("自动滚动需要辅助功能权限").font(AppStyle.Fonts.heading)
            Text("授权后，InkTray 可在按 A 或点击自动滚动时向目标窗口发送平滑滚轮事件；你也可以随时直接手动滚动。")
                .font(AppStyle.Fonts.compact).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppStyle.Space.sm) {
                permissionButton("打开系统设置…", primary: true) {
                    session.openAutoScrollSettings()
                    session.setOverlay(.autoScrollPermission, isPresented: false)
                }
                permissionButton("继续手动滚动") {
                    session.setOverlay(.autoScrollPermission, isPresented: false)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(AppStyle.Space.lg).frame(width: 268)
        .background(ScrollCapturePopoverWindowProbe { session.registerPopoverWindow($0, for: .autoScrollPermission) })
    }

    private func permissionButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        let glass = session.toolbarSkin == .glass
        return Button(action: action) {
            Text(title)
                .padding(.horizontal, glass ? AppStyle.Space.sm : 0)
                .frame(height: glass ? 26 : nil)
                .contentShape(Rectangle())
        }
        .scrollOptionButton(glass: glass) { button in
            if primary { button.buttonStyle(.borderedProminent) } else { button }
        }
        .controlSize(.small).interactivePointer()
    }

    private var cropOptions: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            Text("裁剪长截图").font(AppStyle.Fonts.heading)
            Text("框选范围之外的画面始终不会进入成品。")
                .font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
            VStack(spacing: 2) {
                cropAction(session.axis == .vertical ? "裁剪顶部" : "裁剪左侧",
                           keyHint: "J", symbol: "arrow.up", rotation: session.axis == .vertical ? 0 : -90) {
                    session.cropBeforeCurrent(); session.setOverlay(.crop, isPresented: false)
                }
                cropAction(session.axis == .vertical ? "裁剪底部" : "裁剪右侧",
                           keyHint: "K", symbol: "arrow.up", rotation: session.axis == .vertical ? 180 : 90) {
                    session.cropAfterCurrent(); session.setOverlay(.crop, isPresented: false)
                }
            }.disabled(!canCrop)
            Text("以当前框选画面为界，裁掉开头或结尾多余内容。")
                .font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollCaptureFixedEdges(session: session)
        }.padding(AppStyle.Space.lg).frame(width: 260)
            .background(ScrollCapturePopoverWindowProbe { session.registerPopoverWindow($0, for: .crop) })
    }

    private func cropAction(_ title: String, keyHint: String, symbol: String, rotation: Double = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AppStyle.Space.sm) {
                CaptureSkinGlyph(symbol: symbol, size: 14).rotationEffect(.degrees(rotation))
                Text(title)
                Spacer()
                Text(keyHint)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: AppStyle.Radius.small))
            }
            .padding(.horizontal, session.toolbarSkin == .glass ? AppStyle.Space.sm : 0)
            .frame(height: 28).contentShape(Rectangle())
        }
        .scrollOptionButton(glass: session.toolbarSkin == .glass) { $0.captureToolbarButton() }
        .font(AppStyle.Fonts.compact).accessibilityLabel("\(title)，快捷键 \(keyHint)")
    }
}

private extension View {
    @ViewBuilder func scrollOptionButton<Standard: View>(glass: Bool, selected: Bool = false,
                                                         @ViewBuilder standard: (Self) -> Standard) -> some View {
        if glass { buttonStyle(CaptureGlassOptionButtonStyle(selected: selected)).interactivePointer() }
        else { standard(self) }
    }
}

private struct ScrollCapturePopup<Options: View>: ViewModifier {
    let title: String
    let skin: CaptureSkin
    @Binding var isPresented: Bool
    @ViewBuilder var options: () -> Options

    @ViewBuilder func body(content: Content) -> some View {
        if skin == .glass {
            content.background {
                if isPresented {
                    CaptureGlassPopover(title: title, options: options(), dismiss: { isPresented = false })
                }
            }
        } else {
            content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
                options().background {
                    if skin == .cat {
                        Color.clear.modifier(CaptureToolbarSurface(cornerRadius: AppStyle.Radius.panel))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

/// Interactive pill showing current capture dimensions and axis-move arrow.
/// Clicking (< 3 pt movement) toggles preview visibility; dragging moves the
/// selection frame along the active scroll axis (or freely when ready).
private struct ScrollSelectionMoveButton: NSViewRepresentable {
    let text: String
    let axis: ScrollCaptureAxis
    let isReady: Bool
    let isDragging: Bool
    let previewVisible: Bool
    let onClick: () -> Void
    let onDrag: (CGPoint, Bool) -> Void
    let onDragEnd: () -> Void

    func makeNSView(context: Context) -> ScrollSelectionMoveView {
        let view = ScrollSelectionMoveView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ScrollSelectionMoveView, context: Context) {
        let needsRedraw = view.text != text || view.axis != axis || view.isReady != isReady ||
            view.isDragging != isDragging || view.previewVisible != previewVisible
        view.text = text
        view.axis = axis
        view.isReady = isReady
        view.isDragging = isDragging
        view.previewVisible = previewVisible
        view.onClick = onClick
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
        view.updateAccessibility()
        if needsRedraw {
            view.window?.invalidateCursorRects(for: view)
            view.needsDisplay = true
        }
    }
}

@MainActor private final class ScrollSelectionMoveView: NSView {
    var text = ""
    var axis = ScrollCaptureAxis.vertical
    var isReady = false
    var isDragging = false
    var previewVisible = true
    var onClick: () -> Void = {}
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    var onDragEnd: () -> Void = {}

    private var hovered = false
    private var pressed = false
    private var didDrag = false
    private var anchor = CGPoint.zero
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { nil }

    func updateAccessibility() {
        setAccessibilityLabel("长截图范围 \(text) 像素")
        setAccessibilityValue(previewVisible ? "拼接预览已显示，点击隐藏，拖动移动截图框" : "拼接预览已隐藏，点击显示，拖动移动截图框")
    }

    override func accessibilityPerformPress() -> Bool {
        onClick(); return true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        let cursor: NSCursor = isReady ? .openHand : (axis == .vertical ? .resizeUpDown : .resizeLeftRight)
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        anchor = NSEvent.mouseLocation
        pressed = true
        didDrag = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        let delta = CGPoint(x: point.x - anchor.x, y: point.y - anchor.y)
        if !didDrag {
            guard hypot(delta.x, delta.y) >= 3 else { return }
            didDrag = true
            onDrag(.zero, true)
        }
        onDrag(delta, false)
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        if didDrag {
            didDrag = false
            onDragEnd()
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClick()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pill = bounds.insetBy(dx: 1, dy: 2)
        let bgColor: NSColor
        if isDragging || pressed {
            bgColor = NSColor.controlAccentColor.withAlphaComponent(0.16)
        } else if hovered {
            bgColor = NSColor.labelColor.withAlphaComponent(0.08)
        } else {
            bgColor = NSColor.labelColor.withAlphaComponent(0.05)
        }
        bgColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: AppStyle.Radius.control, yRadius: AppStyle.Radius.control).fill()

        let fg: NSColor = (isDragging || pressed) ? .controlAccentColor : .secondaryLabelColor
        let font = NSFont.monospacedDigitSystemFont(ofSize: AppStyle.Fonts.compactPointSize, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let iconSize: CGFloat = 13
        let gap: CGFloat = 4
        let totalW = textSize.width + gap + iconSize
        let startX = max(pill.minX + 6, (bounds.width - totalW) / 2)
        (text as NSString).draw(at: CGPoint(x: startX, y: (bounds.height - textSize.height) / 2), withAttributes: attrs)

        let icon = InterfaceIcons.image(symbol: "axis-move", size: iconSize, color: fg)
        let iconRect = CGRect(x: startX + textSize.width + gap, y: (bounds.height - iconSize) / 2, width: iconSize, height: iconSize)
        if axis == .horizontal {
            NSGraphicsContext.saveGraphicsState()
            let transform = NSAffineTransform()
            transform.translateX(by: iconRect.midX, yBy: iconRect.midY)
            transform.rotate(byDegrees: 90)
            transform.translateX(by: -iconRect.midX, yBy: -iconRect.midY)
            transform.concat()
            icon.draw(in: iconRect)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            icon.draw(in: iconRect)
        }
    }
}

/// Observe the actual AppKit popover window without taking focus or receiving
/// input. References are weak and owned by the current session overlay, so a
/// disappearing old probe cannot unregister a newly opened popover.
private struct ScrollCapturePopoverWindowProbe: NSViewRepresentable {
    let register: (NSWindow) -> Void
    func makeNSView(context: Context) -> ScrollCapturePopoverProbeView {
        let view = ScrollCapturePopoverProbeView(); view.register = register; return view
    }
    func updateNSView(_ view: ScrollCapturePopoverProbeView, context: Context) {
        view.register = register
        if let window = view.window { register(window) }
    }
}

@MainActor private final class ScrollCapturePopoverProbeView: NSView {
    var register: (NSWindow) -> Void = { _ in }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { register(window) }
    }
}

private struct ScrollCaptureFixedEdges: View {
    @ObservedObject var session: ScrollCaptureSession
    @ScrollToolbarState private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    CaptureSkinGlyph(symbol: "chevron.down", size: 10).rotationEffect(.degrees(expanded ? 0 : -90))
                    Text("裁掉固定边缘")
                    Spacer()
                }
                .padding(.horizontal, session.toolbarSkin == .glass ? AppStyle.Space.sm : 0)
                .frame(height: session.toolbarSkin == .glass ? 28 : nil)
                .contentShape(Rectangle())
            }
            .scrollOptionButton(glass: session.toolbarSkin == .glass, selected: expanded) { $0.buttonStyle(.plain) }
                .interactivePointer().font(AppStyle.Fonts.compact)
                .accessibilityLabel("裁掉固定边缘").accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                HStack(spacing: AppStyle.Space.sm) {
                    insetField("上", key: \.top)
                    insetField("下", key: \.bottom)
                }
                HStack(spacing: AppStyle.Space.sm) {
                    insetField("左", key: \.left)
                    insetField("右", key: \.right)
                }
                Text(session.phase == .ready ? "以像素计，排除固定工具栏、输入框或滚动条。" : "先通过更多操作重新开始，再调整固定边缘。")
                    .font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func insetField(_ title: String, key: WritableKeyPath<ScrollCaptureInsets, Int>) -> some View {
        ScrollCaptureCompactInsetField(session: session, title: title, key: key).disabled(session.phase != .ready)
    }
}

private struct ScrollCaptureCompactInsetField: View {
    @ObservedObject var session: ScrollCaptureSession
    let title: String
    let key: WritableKeyPath<ScrollCaptureInsets, Int>
    @ScrollToolbarState private var editing = false
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(AppStyle.Fonts.compact).foregroundStyle(.secondary)
            NumericInputField(value: Binding(get: { CGFloat(session.insets[keyPath: key]) }, set: { session.setInset(key, value: Int($0.rounded())) }),
                              range: 0...50_000, label: "裁掉固定\(title)边缘像素", editing: $editing)
                .frame(width: 62).padding(.horizontal, 5)
                .modifier(CaptureNumericFieldSurface(editing: editing))
        }
    }
}

private struct ScrollToolbarDragHandle: NSViewRepresentable {
    let onDrag: (CGPoint, Bool) -> Void
    func makeNSView(context: Context) -> ScrollToolbarDragView { let view = ScrollToolbarDragView(); view.onDrag = onDrag; return view }
    func updateNSView(_ view: ScrollToolbarDragView, context: Context) { view.onDrag = onDrag }
}

@MainActor private final class ScrollToolbarDragView: NSView {
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    private var anchor = CGPoint.zero
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel("拖动长截图工具栏")
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
        InterfaceIcons.image(symbol: "grip", size: 14, color: .secondaryLabelColor)
            .draw(in: CGRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14))
    }
    override func mouseDown(with event: NSEvent) { anchor = NSEvent.mouseLocation; onDrag(.zero, true); NSCursor.closedHand.set() }
    override func mouseDragged(with event: NSEvent) {
        let point = NSEvent.mouseLocation
        onDrag(CGPoint(x: point.x - anchor.x, y: point.y - anchor.y), false)
    }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set() }
}
