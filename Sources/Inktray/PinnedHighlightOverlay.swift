import AppKit
import SwiftUI

struct PinnedHighlightOverlay: View {
    let appearance: PinAppearance
    let selected: Bool
    var includeRegularBorder = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            context.withCGContext {
                appearance.drawBorder(in: $0, bounds: CGRect(origin: .zero, size: size),
                                      scale: displayScale, selected: selected, includeRegularBorder: includeRegularBorder)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
            let rect = bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
            guard rect.width > 0, rect.height > 0 else { return }
            context.setStrokeColor(color.cgColor)
            context.stroke(rect, width: lineWidth)
        }
    }
}
