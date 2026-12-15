import AppKit
import SwiftUI

private enum OptionMainFrameKey: EnvironmentKey {
    static let defaultValue: (() -> CGRect?)? = nil
}

extension EnvironmentValues {
    /// Screen coordinates, read when the popup is placed so moving the bars keeps the menu clear.
    var captureOptionMainFrame: (() -> CGRect?)? {
        get { self[OptionMainFrameKey.self] }
        set { self[OptionMainFrameKey.self] = newValue }
    }
}

/// A native popover adds its own opaque material behind a custom glass surface.
/// Anchor a transparent child panel to the button so the shared plate can sample the scene.
@MainActor final class CaptureGlassPopoverPanel: MediaCapturePanel {
    var handleKey: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

struct CaptureGlassPopover<Options: View>: NSViewRepresentable {
    let title: String
    let options: Options
    var handleKey: ((NSEvent) -> Bool)? = nil
    let dismiss: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.configure(options, title: title, scheme: context.environment.colorScheme,
                         mainFrame: context.environment.captureOptionMainFrame, handleKey: handleKey,
                         backdrop: context.environment.captureOptionBackdrop, dismiss: dismiss)
    }
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.close() }

    @MainActor final class Anchor: NSView {
        private let placement = GlassPopoverPlacement()
        private var title = ""
        private var popup: CaptureGlassPopoverPanel?
        private var mainFrame: (() -> CGRect?)?
        private var handleKey: ((NSEvent) -> Bool)?
        private var hosting: NSHostingView<GlassPopoverContent<Options>>?
        private var dismiss: (() -> Void)?
        private var localMouse: Any?
        private var globalMouse: Any?
        private var layoutPending = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(_ options: Options, title: String, scheme: ColorScheme, mainFrame: (() -> CGRect?)?,
                       handleKey: ((NSEvent) -> Bool)?, backdrop: (() -> CaptureGlassBackdrop?)?,
                       dismiss: @escaping () -> Void) {
            self.mainFrame = mainFrame
            self.handleKey = handleKey
            popup?.handleKey = handleKey
            self.title = title
            self.dismiss = dismiss
            let root = GlassPopoverContent(options: options, placement: placement, scheme: scheme, backdrop: { [weak self] in
                guard let sample = backdrop?(), let parent = self?.window, let canvas = parent.contentView as? SelectionView,
                      let frame = self?.popup?.frame else { return nil }
                let topLeft = parent.convertPoint(fromScreen: CGPoint(x: frame.minX, y: frame.maxY))
                return CaptureGlassBackdrop(image: sample.image, canvasSize: sample.canvasSize,
                                            toolbarOrigin: canvas.convert(topLeft, from: nil))
            }) { [weak self] in
                self?.schedulePosition()
            }
            if let hosting { hosting.rootView = root }
            else { hosting = NSHostingView(rootView: root) }
            schedulePosition()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { close() } else { schedulePosition() }
        }

        override func layout() { super.layout(); schedulePosition() }

        @objc private func parentGeometryChanged(_ notification: Notification) { schedulePosition() }

        private func schedulePosition() {
            guard window != nil, hosting != nil, !layoutPending else { return }
            layoutPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.layoutPending = false
                self.position()
            }
        }

        private func position() {
            guard let parent = window, let hosting, let screen = parent.screen, !bounds.isEmpty else { return }
            let size = hosting.fittingSize
            guard size.width > 0, size.height > 0 else { return }
            let anchor = parent.convertToScreen(convert(bounds, to: nil))
            let available = screen.visibleFrame.insetBy(dx: CaptureChromeLayout.margin, dy: CaptureChromeLayout.margin)
            let x = min(max(anchor.midX - size.width / 2, available.minX), available.maxX - size.width).rounded()
            // Open away from the main toolbar. Near a screen edge, clear both bars
            // before placing the menu on the other side of the stack.
            let main = mainFrame?()
            let prefersBelow = main.map { $0.midY > anchor.midY } ?? false
            var top = anchor.maxY, bottom = anchor.minY
            if let main, main.maxX > x, main.minX < x + size.width {
                if prefersBelow { top = max(top, main.maxY + CaptureChromeLayout.gap) }
                else { bottom = min(bottom, main.minY - CaptureChromeLayout.gap) }
            }
            let above = available.maxY - top, below = bottom - available.minY
            let pointUp = prefersBelow ? (below >= size.height || below > above)
                                       : (above < size.height && below > above)
            let y = pointUp ? bottom - size.height : top
            let frame = NSRect(x: x, y: min(max(y, available.minY), available.maxY - size.height).rounded(),
                               width: ceil(size.width), height: ceil(size.height))
            placement.set(pointUp: pointUp, arrowX: anchor.midX - x - GlassPopoverPlacement.margin)

            if let popup {
                if popup.appearance != parent.effectiveAppearance { popup.appearance = parent.effectiveAppearance }
                if popup.frame != frame { popup.setFrame(frame, display: true) }
                return
            }
            let panel = CaptureGlassPopoverPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = title
            panel.level = parent.level
            panel.handleKey = handleKey
            panel.isReleasedWhenClosed = false
            panel.hasShadow = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            panel.appearance = parent.effectiveAppearance
            panel.contentView = hosting
            panel.setFrame(frame, display: false)
            popup = panel
            parent.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            for notification in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(parentGeometryChanged(_:)), name: notification, object: parent)
            }
            let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            localMouse = NSEvent.addLocalMonitorForEvents(matching: mouseDown) { [weak self] event in
                if let self, event.window !== self.popup {
                    let onAnchor = event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                    if !onAnchor { self.dismiss?() }
                }
                return event
            }
            globalMouse = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] _ in
                self?.dismiss?()
            }
        }

        func close() {
            NotificationCenter.default.removeObserver(self)
            if let localMouse { NSEvent.removeMonitor(localMouse) }
            if let globalMouse { NSEvent.removeMonitor(globalMouse) }
            localMouse = nil
            globalMouse = nil
            if let popup {
                popup.parent?.removeChildWindow(popup)
                popup.orderOut(nil)
                popup.close()
            }
            popup = nil
            hosting = nil
            dismiss = nil
            handleKey = nil
        }
    }
}

@MainActor private final class GlassPopoverPlacement: ObservableObject {
    static let margin: CGFloat = 4
    @Published var pointUp = false
    @Published var arrowX: CGFloat = 100

    func set(pointUp: Bool, arrowX: CGFloat) {
        if self.pointUp != pointUp { self.pointUp = pointUp }
        if self.arrowX != arrowX { self.arrowX = arrowX }
    }
}

private struct GlassPopoverContent<Options: View>: View {
    let options: Options
    @ObservedObject var placement: GlassPopoverPlacement
    let scheme: ColorScheme
    let backdrop: () -> CaptureGlassBackdrop?
    let resized: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        options
            .fixedSize()
            .padding(placement.pointUp ? .top : .bottom, GlassPopoverShape.arrowHeight)
            .background {
                CaptureGlassPlate(shape: GlassPopoverShape(pointUp: placement.pointUp, arrowX: placement.arrowX))
                    .allowsHitTesting(false)
            }
            .padding(GlassPopoverPlacement.margin)
            .coordinateSpace(name: "capture-option-bar")
            .environment(\.captureOptionBackdrop, backdrop)
            .environment(\.captureToolbarControls, CaptureToolbarControlPalette(skin: .glass, dark: scheme == .dark, increasedContrast: contrast == .increased))
            .environment(\.captureToolbarSkin, .glass)
            .environment(\.colorScheme, scheme)
            .tint(AppStyle.accent)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in resized() }
    }
}

private struct GlassPopoverShape: InsettableShape {
    static let arrowHeight: CGFloat = 7
    let pointUp: Bool
    let arrowX: CGFloat
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var result = self
        result.inset += amount
        return result
    }

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: inset, dy: inset)
        let body = CGRect(x: bounds.minX, y: bounds.minY + (pointUp ? Self.arrowHeight : 0),
                          width: bounds.width, height: max(0, bounds.height - Self.arrowHeight))
        let x = min(max(arrowX, body.minX + 21), body.maxX - 21)
        let edge = pointUp ? body.minY : body.maxY
        let tip = pointUp ? bounds.minY : bounds.maxY
        var arrow = Path()
        arrow.move(to: CGPoint(x: x - Self.arrowHeight, y: edge))
        arrow.addLine(to: CGPoint(x: x, y: tip))
        arrow.addLine(to: CGPoint(x: x + Self.arrowHeight, y: edge))
        arrow.closeSubpath()
        return Path(roundedRect: body, cornerRadius: 14, style: .continuous).union(arrow)
    }
}
