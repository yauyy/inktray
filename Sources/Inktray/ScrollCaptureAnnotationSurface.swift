import AppKit
import SwiftUI

/// A paused, pixel-aligned view of the stitched image in the original capture
/// frame. Both panels are excluded by ScreenCaptureService, like the toolbar.
@MainActor final class ScrollCaptureAnnotationSurface: NSObject {
    let panel: MediaCapturePanel
    let options: MediaCapturePanel
    let canvas: CanvasView
    let scrollView: NSScrollView
    private let scale: CGFloat
    private let optionsHost: NSHostingView<CaptureAnnotationOptionsView>
    var onViewportChange: ((CGRect) -> Void)?

    init(document: ImageDocument, region: CaptureMediaRegion, axis: ScrollCaptureAxis,
         viewport: CGRect, skin: CaptureSkin, toolbarFrame: @escaping () -> CGRect?) {
        func makePanel(_ title: String, frame: CGRect) -> MediaCapturePanel {
            let panel = MediaCapturePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
            panel.title = title
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.acceptsMouseMovedEvents = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            return panel
        }
        panel = makePanel("InkTray · 长截图标注", frame: region.rect)
        options = makePanel("InkTray · 长截图标注选项", frame: .zero)
        optionsHost = NSHostingView(rootView: CaptureAnnotationOptionsView(document: document,
            skinOverride: skin, floatingPanel: true, mainToolbarFrame: toolbarFrame))
        optionsHost.sizingOptions = [.intrinsicContentSize]
        options.contentView = optionsHost
        scale = axis == .vertical ? region.rect.width / document.size.width : region.rect.height / document.size.height
        let view = StitchedScrollView(frame: CGRect(origin: .zero, size: region.rect.size))
        view.horizontal = axis == .horizontal
        view.drawsBackground = false
        view.borderType = .noBorder
        view.scrollerStyle = .overlay
        view.hasVerticalScroller = axis == .vertical
        view.hasHorizontalScroller = axis == .horizontal
        view.autohidesScrollers = true
        view.horizontalScrollElasticity = .none
        view.verticalScrollElasticity = .none
        scrollView = view
        canvas = CanvasView(document: document, scrollCapture: true)
        canvas.setFrameSize(CGSize(width: document.size.width * scale, height: document.size.height * scale))
        view.documentView = canvas
        panel.contentView = view
        super.init()
        view.layoutSubtreeIfNeeded()
        view.contentView.scroll(to: CGPoint(x: viewport.minX * scale, y: viewport.minY * scale))
        view.reflectScrolledClipView(view.contentView)
        view.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: view.contentView)
    }

    var visiblePixels: CGRect {
        scrollView.documentVisibleRect.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    }

    @objc private func viewportChanged() { onViewportChange?(visiblePixels) }

    func show(below toolbar: NSWindow) {
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
        toolbar.order(.above, relativeTo: panel.windowNumber)
    }

    func optionsSize(skin: CaptureSkin) -> CGSize? {
        guard canvas.document.tool != .select else { return nil }
        if optionsHost.rootView.skinOverride != skin { optionsHost.rootView.skinOverride = skin }
        optionsHost.layoutSubtreeIfNeeded()
        let size = optionsHost.fittingSize
        return size.width > 0 && size.height > 0 ? size : nil
    }

    func positionOptions(_ frame: CGRect?) {
        guard let frame else { options.orderOut(nil); return }
        if options.frame != frame { options.setFrame(frame, display: true) }
        if !options.isVisible { options.orderFrontRegardless() }
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        onViewportChange = nil
        for window in [options, panel] {
            window.orderOut(nil)
            window.contentView = nil
        }
    }
}

@MainActor private final class StitchedScrollView: NSScrollView {
    var horizontal = false

    override func scrollWheel(with event: NSEvent) {
        guard horizontal, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let documentView else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll)
        let limit = max(0, documentView.bounds.width - contentView.bounds.width)
        contentView.scroll(to: CGPoint(x: min(limit, max(0, contentView.bounds.minX - delta)), y: 0))
        reflectScrolledClipView(contentView)
    }
}
