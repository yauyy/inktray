import AppKit
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

/// The settings preview shares the capture icons and surface. Only a completed drop updates settings.
struct CaptureToolbarEditor<Item: Identifiable & Hashable>: View {
    @Binding var configuration: CaptureToolbarConfiguration
    let axis: Axis
    let order: WritableKeyPath<CaptureToolbarConfiguration, [Item]>
    let hidden: WritableKeyPath<CaptureToolbarConfiguration, Set<Item>>
    let title: (Item) -> String
    let symbol: (Item) -> String
    var hasShapeMenu: (Item) -> Bool = { _ in false }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var coordinateSpace
    @StateObject private var area = ToolbarEditorAreaReference()
    @ViewState private var frames: [ToolbarEditorRegion<Item>: CGRect] = [:]
    @ViewState private var drag: Drag?
    @ViewState private var hoveredItem: Item?

    private struct Drag {
        let item: Item
        let location: CGPoint
    }

    private enum Destination: Equatable {
        case toolbar(before: Item?)
        case hidden
    }

    private var isHorizontal: Bool { axis == .horizontal }
    private var items: [Item] { configuration[keyPath: order] }
    private var hiddenItems: Set<Item> { configuration[keyPath: hidden] }
    private var visibleItems: [Item] { items.filter { !hiddenItems.contains($0) } }
    private var itemWidth: CGFloat { isHorizontal ? 27 : CaptureChromeLayout.sideButtonSize }
    private var spacing: CGFloat { isHorizontal ? 1 : CaptureChromeLayout.gap }
    private var defaultOrder: [Item] { CaptureToolbarConfiguration()[keyPath: order] }

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
            HStack(spacing: AppStyle.Space.md) {
                Text(isHorizontal ? "左右拖动图标排序，点按可隐藏或恢复。" : "上下拖动图标排序，点按可隐藏或恢复。")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("恢复默认") { restoreDefaults() }
                    .appActionButton()
                    .disabled(items == defaultOrder && hiddenItems.isEmpty)
                    .accessibilityLabel(isHorizontal ? "恢复底部工具栏默认布局" : "恢复右侧操作栏默认布局")
            }
            .font(AppStyle.Fonts.caption)
            if isHorizontal {
                toolbar
                hiddenTray
            } else {
                HStack(spacing: AppStyle.Space.lg) {
                    hiddenTray
                    VStack(alignment: .trailing, spacing: spacing) {
                        ForEach(visibleItems) { item in
                            Text(title(item))
                                .font(AppStyle.Fonts.caption)
                                .foregroundStyle(.secondary)
                                .frame(height: CaptureChromeLayout.sideButtonSize)
                        }
                    }
                    .accessibilityHidden(true)
                    toolbar
                }
            }
        }
        .coordinateSpace(name: coordinateSpace)
        .background(ToolbarEditorArea(reference: area))
        .overlay(alignment: .topLeading) { dragFeedback.allowsHitTesting(false).accessibilityHidden(true) }
        .onPreferenceChange(ToolbarEditorFrames<Item>.self) { frames = $0 }
        .onDisappear { drag = nil; hoveredItem = nil }
        .onChange(of: configuration) { _, _ in hoveredItem = nil }
        .padding(.bottom, AppStyle.Space.lg)
    }

    private var toolbar: some View {
        let layout = isHorizontal ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
        return layout {
            if isHorizontal { fixedIcon("grip", width: 16, title: "工具栏拖动手柄") }
            if visibleItems.isEmpty {
                InterfaceIcon(symbol: "plus", size: 14)
                    .foregroundStyle(.tertiary)
                    .frame(width: itemWidth, height: 32)
            }
            ForEach(visibleItems) { item in
                tile(item, isHidden: false).background(regionFrame(.item(item)))
            }
            if isHorizontal { fixedIcon("ellipsis", width: itemWidth, title: "更多操作") }
        }
        .padding(.horizontal, isHorizontal ? AppStyle.Space.sm : AppStyle.Space.xs)
        .padding(.vertical, AppStyle.Space.sm)
        .modifier(CaptureToolbarSurface())
        .background(regionFrame(.toolbar))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isHorizontal ? "底部工具栏预览" : "右侧操作栏预览")
    }

    private var hiddenTray: some View {
        let isTarget = drag.map { destination(for: $0) == .hidden && !hiddenItems.contains($0.item) } ?? false
        return HStack(spacing: AppStyle.Space.sm) {
            Text("已隐藏").font(AppStyle.Fonts.caption.weight(.medium))
            if hiddenItems.isEmpty {
                Text("拖到这里隐藏").font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: AppStyle.Space.xs) {
                    ForEach(items.filter { hiddenItems.contains($0) }) { item in
                        tile(item, isHidden: true)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 48)
        .padding(.horizontal, AppStyle.Space.md)
        .background(isTarget ? AppStyle.accent.opacity(0.10) : Color.primary.opacity(0.025),
                    in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                .strokeBorder(isTarget ? AppStyle.accent : Color.primary.opacity(0.24),
                              style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .allowsHitTesting(false)
        }
        .background(regionFrame(.hidden))
    }

    private func fixedIcon(_ symbol: String, width: CGFloat, title: String) -> some View {
        CaptureSkinGlyph(symbol: symbol, size: symbol == "grip" ? 13 : 18)
            .foregroundStyle(.tertiary)
            .frame(width: width, height: 32)
            .help(title)
    }

    private func icon(_ item: Item, showMenu: Bool) -> some View {
        let withChevron = showMenu && hasShapeMenu(item)
        return HStack(spacing: 1) {
            CaptureSkinGlyph(symbol: symbol(item))
            if withChevron { CaptureSkinGlyph(symbol: "chevron.down", size: 8) }
        }
        .frame(width: itemWidth + (withChevron ? 8 : 0), height: 32)
    }

    private func tile(_ item: Item, isHidden: Bool) -> some View {
        let tip = isHidden ? "\(title(item)) · 点按恢复显示，也可拖回工具栏" : "\(title(item)) · 拖动排序，点按隐藏"
        let isHovered = hoveredItem == item && drag == nil
        return Button {
            toggleVisibility(item)
        } label: {
            icon(item, showMenu: !isHidden)
                .foregroundStyle(Color.primary.opacity(isHovered ? 0.95 : 0.75))
                .background(Color.primary.opacity(isHovered ? 0.10 : (isHidden ? 0.055 : 0)),
                            in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
                .opacity(drag?.item == item ? 0.22 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay {
            ToolbarItemDragInput(
                area: area, toolTip: tip,
                onClick: { toggleVisibility(item) },
                onMove: { location in drag = location.map { Drag(item: item, location: $0) } },
                onFinish: { location in finishDrag(item, at: location) }
            )
            .accessibilityHidden(true)
        }
        .onToolbarHover { hovering in
            if hovering { hoveredItem = item }
            else if hoveredItem == item { hoveredItem = nil }
        }
        .contextMenu {
            Button(isHidden ? "显示在工具栏" : "从工具栏隐藏") { toggleVisibility(item) }
            if !isHidden {
                Divider()
                Button("向前移动") { move(item, by: -1) }.disabled(visibleItems.first == item)
                Button("向后移动") { move(item, by: 1) }.disabled(visibleItems.last == item)
            }
        }
        .focusable(interactions: .edit)
        .appControlFocus(radius: AppStyle.Radius.control)
        .onKeyPress(keys: [.space, .return], phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
            toggleVisibility(item)
            return .handled
        }
        .onKeyPress(keys: isHorizontal ? [.leftArrow, .rightArrow] : [.upArrow, .downArrow]) { press in
            guard !isHidden, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
            move(item, by: press.key == (isHorizontal ? .leftArrow : .upArrow) ? -1 : 1)
            return .handled
        }
        .accessibilityLabel(title(item))
        .accessibilityValue(isHidden ? "已隐藏" : "显示中")
        .accessibilityHint(isHidden ? "按下以恢复显示" : "按下以隐藏，使用方向键调整顺序")
        .accessibilityAction(named: Text("向前移动")) { move(item, by: -1) }
        .accessibilityAction(named: Text("向后移动")) { move(item, by: 1) }
    }

    private func regionFrame(_ region: ToolbarEditorRegion<Item>) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ToolbarEditorFrames<Item>.self,
                                   value: [region: proxy.frame(in: .named(coordinateSpace))])
        }
        .allowsHitTesting(false)
    }

    private func destination(for drag: Drag) -> Destination? {
        if frames[.hidden]?.contains(drag.location) == true { return .hidden }
        guard frames[.toolbar]?.contains(drag.location) == true else { return nil }
        let next = visibleItems.first { item in
            guard item != drag.item, let frame = frames[.item(item)] else { return false }
            return isHorizontal ? drag.location.x < frame.midX : drag.location.y < frame.midY
        }
        return .toolbar(before: next)
    }

    @ViewBuilder private var dragFeedback: some View {
        if let drag {
            if case .toolbar(let next) = destination(for: drag), let marker = markerFrame(before: next, dragging: drag.item) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(AppStyle.accent)
                    .frame(width: marker.width, height: marker.height)
                    .position(x: marker.midX, y: marker.midY)
            }
            icon(drag.item, showMenu: false)
                .foregroundStyle(.primary)
                .background(AppStyle.card, in: RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous).strokeBorder(AppStyle.accent.opacity(0.6), lineWidth: 1) }
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                .position(x: drag.location.x - (isHorizontal ? 0 : 20),
                          y: drag.location.y - (isHorizontal ? 20 : 0))
        }
    }

    private func markerFrame(before next: Item?, dragging item: Item) -> CGRect? {
        guard let toolbar = frames[.toolbar] else { return nil }
        let nextFrame = next.flatMap { frames[.item($0)] }
        let lastFrame = visibleItems.last { $0 != item }.flatMap { frames[.item($0)] }
        if isHorizontal {
            let x = nextFrame.map { $0.minX - spacing / 2 } ?? lastFrame.map { $0.maxX + spacing / 2 } ?? toolbar.midX
            return CGRect(x: x - 1, y: toolbar.midY - 13, width: 2, height: 26)
        }
        let y = nextFrame.map { $0.minY - spacing / 2 } ?? lastFrame.map { $0.maxY + spacing / 2 } ?? toolbar.midY
        return CGRect(x: toolbar.midX - 13, y: y - 1, width: 26, height: 2)
    }

    private func finishDrag(_ item: Item, at location: CGPoint?) {
        drag = nil
        guard let location, let target = destination(for: Drag(item: item, location: location)) else { return }
        switch target {
        case .toolbar(let next): place(item, before: next)
        case .hidden:
            if !hiddenItems.contains(item) { toggleVisibility(item) }
        }
    }

    private func toggleVisibility(_ item: Item) {
        var updated = configuration
        if updated[keyPath: hidden].remove(item) == nil { updated[keyPath: hidden].insert(item) }
        apply(updated)
    }

    private func restoreDefaults() {
        var updated = configuration
        updated[keyPath: order] = defaultOrder
        updated[keyPath: hidden] = []
        apply(updated)
    }

    private func move(_ item: Item, by offset: Int) {
        let visible = visibleItems
        guard let index = visible.firstIndex(of: item), visible.indices.contains(index + offset) else { return }
        let next = offset < 0 ? visible[index + offset] : visible.dropFirst(index + offset + 1).first
        place(item, before: next)
    }

    private func place(_ item: Item, before next: Item?) {
        guard items.contains(item) else { return }
        if let index = visibleItems.firstIndex(of: item), visibleItems.dropFirst(index + 1).first == next { return }
        var updated = configuration
        var reordered = items.filter { $0 != item }
        reordered.insert(item, at: next.flatMap { reordered.firstIndex(of: $0) } ?? reordered.endIndex)
        updated[keyPath: order] = reordered
        updated[keyPath: hidden].remove(item)
        apply(updated)
    }

    private func apply(_ updated: CaptureToolbarConfiguration) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { configuration = updated }
    }
}

private enum ToolbarEditorRegion<Item: Hashable>: Hashable {
    case toolbar, hidden, item(Item)
}

private struct ToolbarEditorFrames<Item: Hashable>: PreferenceKey {
    static var defaultValue: [ToolbarEditorRegion<Item>: CGRect] { [:] }
    static func reduce(value: inout [ToolbarEditorRegion<Item>: CGRect], nextValue: () -> [ToolbarEditorRegion<Item>: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

@MainActor private final class ToolbarEditorAreaReference: ObservableObject {
    weak var view: ToolbarEditorAreaView?
}

/// Supplies the editor's flipped AppKit coordinates and its visible bounds inside the settings scroll view.
private struct ToolbarEditorArea: NSViewRepresentable {
    let reference: ToolbarEditorAreaReference

    func makeNSView(context: Context) -> ToolbarEditorAreaView {
        let view = ToolbarEditorAreaView()
        reference.view = view
        return view
    }

    func updateNSView(_ view: ToolbarEditorAreaView, context: Context) { reference.view = view }
}

private final class ToolbarEditorAreaView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Keeps mouse tracking and Esc handling on the source tile while the preview draws the drag feedback.
private struct ToolbarItemDragInput: NSViewRepresentable {
    let area: ToolbarEditorAreaReference
    let toolTip: String
    let onClick: () -> Void
    let onMove: (CGPoint?) -> Void
    let onFinish: (CGPoint?) -> Void

    func makeNSView(context: Context) -> ToolbarItemDragView { ToolbarItemDragView() }

    func updateNSView(_ view: ToolbarItemDragView, context: Context) {
        view.area = area
        view.toolTip = toolTip
        view.onClick = onClick
        view.onMove = onMove
        view.onFinish = onFinish
    }

    static func dismantleNSView(_ view: ToolbarItemDragView, coordinator: ()) { view.cancelDrag() }
}

private final class ToolbarItemDragView: NSView {
    weak var area: ToolbarEditorAreaReference?
    var onClick: () -> Void = {}
    var onMove: (CGPoint?) -> Void = { _ in }
    var onFinish: (CGPoint?) -> Void = { _ in }
    private var anchor: CGPoint?
    private var isDragging = false
    private weak var previousResponder: NSResponder?

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: anchor == nil ? .openHand : .closedHand) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { super.mouseDown(with: event); return }
        guard let editor = area?.view, let window, editor.window === window else { return }
        anchor = event.locationInWindow
        previousResponder = window.firstResponder
        window.makeFirstResponder(self)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let location = event.locationInWindow
        guard isDragging || hypot(location.x - anchor.x, location.y - anchor.y) >= 4 else { return }
        isDragging = true
        onMove(editorLocation(location))
    }

    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }
        let wasDragging = isDragging
        let location = event.locationInWindow
        let dropLocation = editorLocation(location)
        endTracking()
        if wasDragging { onFinish(dropLocation) }
        else if dropLocation != nil && bounds.contains(convert(location, from: nil)) { onClick() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && anchor != nil { cancelDrag() }
        else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { cancelDrag() }

    func cancelDrag() {
        guard anchor != nil else { return }
        endTracking()
        onFinish(nil)
    }

    private func editorLocation(_ location: CGPoint) -> CGPoint? {
        guard let editor = area?.view, let window, window.isKeyWindow, editor.window === window else { return nil }
        let point = editor.convert(location, from: nil)
        return editor.bounds.intersection(editor.visibleRect).contains(point) ? point : nil
    }

    private func endTracking() {
        anchor = nil
        isDragging = false
        if window?.firstResponder === self { window?.makeFirstResponder(previousResponder) }
        previousResponder = nil
        window?.invalidateCursorRects(for: self)
    }
}
