import AppKit
import SwiftUI

/// Use the same backing-pixel grid as PinnedImageView, including for small GIFs.
struct PinnedHighlightOverlay: NSViewRepresentable {
    let appearance: PinAppearance
    let selected: Bool
    var includeRegularBorder = false

    func makeNSView(context: Context) -> BorderView { BorderView() }
    func updateNSView(_ view: BorderView, context: Context) {
        view.overlay = self
        view.needsDisplay = true
    }

    final class BorderView: NSView {
        var overlay: PinnedHighlightOverlay?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let overlay, let window, let context = NSGraphicsContext.current?.cgContext else { return }
            overlay.appearance.drawBorder(in: context, bounds: bounds, scale: window.backingScaleFactor,
                                          selected: overlay.selected, includeRegularBorder: overlay.includeRegularBorder)
        }
    }
}

extension PinAppearance {
    func drawBorder(in context: CGContext, bounds: CGRect, scale: CGFloat, selected: Bool, includeRegularBorder: Bool) {
        let highlighted = selected && highlightStyle != .none
        guard highlighted || (includeRegularBorder && borderEnabled) else { return }

        let color = Self.color(highlighted ? highlightColor : borderColor)
        let width = highlighted ? highlightWidth : borderWidth
        context.saveGState()
        defer { context.restoreGState() }
        context.setShouldAntialias(false)

        if highlighted && highlightStyle == .glow {
            for spread in stride(from: 7.0, through: 1.0, by: -1) {
                stroke(color.withAlphaComponent(0.035), pixels: width + spread * 2)
            }
        }
        stroke(color, pixels: width)

        func stroke(_ color: NSColor, pixels: Double) {
            let lineWidth = CGFloat(pixels) / max(1, scale)
            guard min(bounds.width, bounds.height) > lineWidth else { return }
            // Keep both edges on pixel boundaries instead of stroking a half-pixel path.
            let inside = bounds.insetBy(dx: lineWidth, dy: lineWidth)
            context.setFillColor(color.cgColor)
            context.beginPath()
            context.addRect(bounds)
            if !inside.isEmpty { context.addRect(inside) }
            context.fillPath(using: .evenOdd)
        }
    }
}
