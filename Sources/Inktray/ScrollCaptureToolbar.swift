import AppKit
import SwiftUI

private typealias ScrollToolbarState<Value> = SwiftUI.State<Value>

struct ScrollCaptureToolbar: View {
    @ObservedObject var session: ScrollCaptureSession
    var availableWidth: CGFloat?
    @ScrollToolbarState private var pendingAxis: ScrollCaptureAxis?

    private var ready: Bool { session.phase == .ready }
    private var rangeDimensions: String {
        let size = session.region.pixelSize
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    var body: some View {
        let width = availableWidth ?? (session.region.screen?.visibleFrame ?? session.region.screenFrame).width
        // A borderless panel asks its host for an unconstrained intrinsic size.
        // Choose the row count before measuring, so no icon gets clipped.
        return Group {
            if width >= 960 {
                CaptureToolbar(skin: session.toolbarSkin) {
                    grip
                    annotations
                    CaptureToolbarDivider()
                    controls
                }
            } else {
                let inset = session.toolbarSkin == .glass ? CaptureChromeLayout.glassVerticalInset : 0
                VStack(spacing: CaptureChromeLayout.gap - 2 * inset) {
                    CaptureToolbar(skin: session.toolbarSkin) { grip; controls }
                    CaptureToolbar(skin: session.toolbarSkin) { annotations }
                }
            }
        }
        .fixedSize()
        .environment(\.useToolbarIconCatalog, true)
        .confirmationDialog("切换方向将重新开始当前长图", isPresented: overlayBinding(.axis), titleVisibility: .visible) {
            Button("切换并重新开始", role: .destructive) {
                if let pendingAxis { session.setAxis(pendingAxis) }
                pendingAxis = nil
            }
            Button("保留当前方向", role: .cancel) { pendingAxis = nil }
        }
    }

    private var grip: some View {
        CaptureToolbarGrip(label: "拖动长截图工具栏", onDrag: session.dragToolbar, onReset: session.resetToolbarPosition)
    }

    @ViewBuilder private var annotations: some View {
        MarkTools(document: session.annotationDocument, includeCrop: false,
                  showsToolSelection: session.isAnnotating && !session.isPickingColor)
            .disabled(!session.isCollecting)
            .allowsHitTesting(session.isCollecting)
        CaptureChromeButton(symbol: "eyedropper", title: session.isPickingColor ? "取消取色" : "取色",
                            role: .tool(active: session.isPickingColor)) { session.toggleColorPicker() }
            .disabled(!session.isCollecting)
    }

    @ViewBuilder private var controls: some View {
        moveAndPreviewControl
        directionButton
        CaptureToolbarDivider()
        SettingsTabs(title: "长截图方向", selection: axisBinding,
                     options: ScrollCaptureAxis.allCases.map { SettingsTab(value: $0, title: $0.title) }, compact: true)
            .frame(width: 90).disabled(!session.canConfigure)
        autoScrollButton
        playbackButton
        CaptureChromeButton(symbol: "pin", title: "贴图 (⌘T)") { session.requestFinish(action: .pin) }
            .disabled(!session.isCollecting)
        CaptureChromeButton(symbol: "square.and.arrow.down", title: "保存长截图 (⌘S)") { session.requestFinish(action: .save) }
            .disabled(!session.isCollecting)
        CaptureChromeButton(symbol: "document.on.document", title: "复制长截图并关闭 (⌘C)") { session.requestFinish(action: .copy) }
            .disabled(!session.isCollecting)
        CaptureChromeButton(symbol: "xmark", title: "取消长截图 (Esc)") { session.cancel() }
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
        .frame(width: 114, height: AppStyle.Size.iconButton)
        .disabled(!session.canConfigure)
        .help(session.isAnnotating ? "点击切换长图预览，继续拼接后可拖动选区。" : "范围 \(rangeDimensions) px · 已拼接 \(session.dimensions)。点击\(session.showPreview ? "隐藏" : "显示")预览；按住拖动可\(ready ? "自由移动截图框" : session.axis == .vertical ? "上下扫动补全长图" : "左右扫动补全长图")。")
    }

    private var axisBinding: Binding<ScrollCaptureAxis> {
        Binding(get: { session.axis }, set: { value in
            guard value != session.axis else { return }
            if (session.snapshot?.segmentCount ?? 0) > 1 || session.isAnnotating || session.annotationDocument.canUndo || session.annotationDocument.canRedo {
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
            .frame(width: 24, height: AppStyle.Size.iconButton)
            .foregroundStyle(.secondary)
            .help("当前滚动方向：\(directionTitle)")
            .accessibilityLabel("当前长截图滚动方向").accessibilityValue(directionTitle)
    }

    private var autoScrollButton: some View {
        CaptureChromeButton(
            symbol: "auto-scroll",
            title: session.autoScrolling ? "停止自动滚动 (A)" : "自动滚动 (A)",
            role: .toggle(on: session.autoScrolling)
        ) { session.toggleAutoScroll() }
        .modifier(ScrollCapturePopup(title: "自动滚动需要辅助功能权限", skin: session.toolbarSkin, isPresented: overlayBinding(.autoScrollPermission)) {
            autoScrollPermissionPopover
        })
        .disabled(!session.canConfigure)
    }

    @ViewBuilder private var playbackButton: some View {
        if session.phase == .starting || session.phase == .finishing {
            ProgressView().controlSize(.small).frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                .help(session.phase == .starting ? "正在准备长截图" : "正在生成长截图")
                .accessibilityLabel(session.phase == .starting ? "正在准备长截图" : "正在生成长截图")
        } else {
            CaptureChromeButton(symbol: session.phase == .capturing ? "pause-outline" : "play-outline",
                          title: ready ? "开始长截图 (L)" : session.phase == .capturing ? "暂停长截图 (L)" : "继续长截图 (L)") {
                if ready { session.start() } else { session.pauseOrResume() }
            }.disabled(!session.canConfigure)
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
private struct ScrollSelectionMoveButton: View {
    @Environment(\.captureToolbarControls) private var palette
    @Environment(\.isEnabled) private var enabled
    @ScrollToolbarState private var hovered = false
    @ScrollToolbarState private var pressed = false
    let text: String
    let axis: ScrollCaptureAxis
    let isReady: Bool
    let isDragging: Bool
    let previewVisible: Bool
    let onClick: () -> Void
    let onDrag: (CGPoint, Bool) -> Void
    let onDragEnd: () -> Void

    var body: some View {
        let active = enabled && (pressed || isDragging)
        let shape = RoundedRectangle(cornerRadius: palette.skin == .glass ? 14 : AppStyle.Radius.control,
                                     style: .continuous)
        HStack(spacing: AppStyle.Space.xs) {
            Text(text).font(AppStyle.Fonts.compact.weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.78)
            CaptureSkinGlyph(symbol: "axis-move")
                .rotationEffect(.degrees(axis == .horizontal ? 90 : 0))
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(active ? palette.accent : Color.secondary)
        .background {
            shape.fill(active ? palette.accent.opacity(0.16) : Color.primary.opacity(hovered && enabled ? 0.09 : 0.05))
                .padding(.vertical, 2)
        }
        .accessibilityHidden(true)
        .overlay {
            ScrollSelectionInput(cursor: isReady ? .openHand : axis == .vertical ? .resizeUpDown : .resizeLeftRight,
                                 label: "长截图范围 \(text) 像素",
                                 value: previewVisible ? "拼接预览已显示，点击隐藏，拖动移动截图框" : "拼接预览已隐藏，点击显示，拖动移动截图框",
                                 pressed: $pressed, onClick: onClick, onDrag: onDrag, onDragEnd: onDragEnd)
        }
        .onToolbarHover { hovered = $0 }
        .opacity(enabled ? 1 : 0.35)
    }
}

private struct ScrollSelectionInput: NSViewRepresentable {
    let cursor: NSCursor
    let label: String
    let value: String
    @Binding var pressed: Bool
    let onClick: () -> Void
    let onDrag: (CGPoint, Bool) -> Void
    let onDragEnd: () -> Void

    func makeNSView(context: Context) -> Input {
        let view = Input()
        view.setAccessibilityIdentifier("scroll-selection-range")
        return view
    }

    func updateNSView(_ view: Input, context: Context) {
        let enabled = context.environment.isEnabled
        let changed = view.input?.cursor !== cursor || view.enabled != enabled
        view.input = self
        view.enabled = enabled
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityEnabled(enabled)
        view.setAccessibilityLabel(label)
        view.setAccessibilityValue(value)
        if changed { view.window?.invalidateCursorRects(for: view) }
    }

    final class Input: NSView {
        var input: ScrollSelectionInput?
        var enabled = true
        private var anchor: CGPoint?
        private var didDrag = false

        override func accessibilityPerformPress() -> Bool {
            guard enabled, let input else { return false }
            input.onClick()
            return true
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            if enabled, let input { addCursorRect(bounds, cursor: input.cursor) }
        }

        override func mouseDown(with event: NSEvent) {
            guard enabled, let window else { return }
            anchor = window.convertPoint(toScreen: event.locationInWindow)
            didDrag = false
            input?.pressed = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, let anchor, let window else { return }
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let delta = CGPoint(x: point.x - anchor.x, y: point.y - anchor.y)
            if !didDrag {
                guard hypot(delta.x, delta.y) >= 3 else { return }
                didDrag = true
                input?.onDrag(.zero, true)
            }
            input?.onDrag(delta, false)
        }

        override func mouseUp(with event: NSEvent) {
            guard anchor != nil else { return }
            anchor = nil
            input?.pressed = false
            if didDrag {
                didDrag = false
                input?.onDragEnd()
            } else if enabled && bounds.contains(convert(event.locationInWindow, from: nil)) {
                input?.onClick()
            }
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
