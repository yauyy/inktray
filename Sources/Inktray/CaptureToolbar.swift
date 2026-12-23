import AppKit
import SwiftUI

/// Floating controls must respond while the app being captured is still active.
@MainActor final class CaptureToolbarHost<Content: View>: NSHostingView<Content> {
    var onSizeChange: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }
}

/// One row for screenshots, the image editor, scrolling capture, recording and playback.
/// A separate panel reserves room for the animated glass edge. The capture canvas
/// already reserves that space and supplies the width of its travelling lens.
struct CaptureToolbar<Controls: View>: View {
    enum Placement {
        case panel, canvas, editor
        case expandingCanvas(lift: CGFloat)
    }

    let skin: CaptureSkin
    var placement: Placement = .panel
    var message: String?
    var messageWidth: CGFloat?
    @ViewBuilder let controls: Controls

    var body: some View {
        Group {
            switch placement {
            case .panel:
                row.modifier(CaptureFloatingToolbarInsets()).fixedSize()
            case .editor:
                row.fixedSize()
            case .canvas:
                row
            case .expandingCanvas(let lift):
                controls.modifier(CaptureToolbarSurface(glassTrackHeight: CaptureChromeLayout.glassTrackHeight + 1.6 * lift))
            }
        }
        .environment(\.captureToolbarSkin, skin)
        .modifier(KeyboardFocusPresentation(navigationOnly: true))
    }

    private var row: some View {
        let glass = skin == .glass
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: CaptureChromeLayout.buttonSpacing) { controls }
                .frame(height: glass ? CaptureChromeLayout.glassTrackHeight : AppStyle.Size.iconButton)
            if let message {
                Text(message).font(AppStyle.Fonts.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: messageWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4).padding(.bottom, glass ? 6 : 2)
            }
        }
        .padding(.horizontal, AppStyle.Space.sm).padding(.vertical, glass ? 0 : AppStyle.Space.sm)
        .modifier(CaptureToolbarSurface(glassCornerRadius: message == nil ? nil : 14))
    }
}

struct CaptureToolbarDivider: View {
    var body: some View {
        Divider().frame(height: 22).padding(.horizontal, CaptureChromeLayout.buttonSpacing)
    }
}

struct CaptureToolbarGrip: View {
    @Environment(\.captureToolbarSkin) private var skin
    var scale: CGFloat = 1
    var label = "拖动工具栏"
    let onDrag: (CGPoint, Bool) -> Void
    let onReset: () -> Void

    var body: some View {
        CaptureDragHandle(label: label, onDrag: onDrag, onReset: onReset)
            .frame(width: CaptureChromeLayout.gripWidth(skin) * scale, height: AppStyle.Size.iconButton)
            .overlay(alignment: .top) {
                if skin == .cat, let cat = CaptureToolbarArt.perched {
                    Image(nsImage: cat).resizable().scaledToFit().frame(width: 34, height: 15)
                        .offset(y: -7).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .zIndex(skin == .glass ? 1 : 0) // Keep both columns of grip dots above the raised lens.
    }
}

private struct CaptureDragHandle: NSViewRepresentable {
    let label: String
    let onDrag: (CGPoint, Bool) -> Void
    let onReset: () -> Void
    func makeNSView(context: Context) -> CaptureDragHandleView {
        CaptureDragHandleView()
    }
    func updateNSView(_ view: CaptureDragHandleView, context: Context) {
        view.setAccessibilityLabel(label)
        view.onDrag = onDrag; view.onReset = onReset
    }
}

@MainActor final class CaptureDragHandleView: NSView {
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    var onReset: () -> Void = {}
    private var dragOrigin: CGPoint?
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        toolTip = "拖动调整工具栏位置，双击归位"
    }
    required init?(coder: NSCoder) { nil }
    override func accessibilityPerformPress() -> Bool { onReset(); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: dragOrigin == nil ? .openHand : .closedHand) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.withAlphaComponent(0.5).setFill()
        for x in [bounds.midX - 2, bounds.midX + 2] {
            for y in [bounds.midY - 5, bounds.midY, bounds.midY + 5] { NSBezierPath(ovalIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)).fill() }
        }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { dragOrigin = nil; onReset(); return }
        dragOrigin = screenLocation(of: event); onDrag(.zero, true); NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let dragOrigin else { return }
        let p = screenLocation(of: event)
        onDrag(CGPoint(x: p.x - dragOrigin.x, y: dragOrigin.y - p.y), false)
    }
    override func mouseUp(with event: NSEvent) { dragOrigin = nil; NSCursor.openHand.set() }
    private func screenLocation(of event: NSEvent) -> CGPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }
}
