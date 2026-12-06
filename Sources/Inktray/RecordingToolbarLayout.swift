import AppKit

/// Recording controls are separate windows. Position the visible toolbar plates in
/// AppKit screen coordinates, then restore each window's transparent animation insets.
enum RecordingToolbarLayout {
    struct Frames {
        let main: CGRect
        let options: CGRect?
    }

    static func frames(anchor: CGRect, bounds: CGRect, mainSize: CGSize, optionsSize: CGSize?,
                       toolbarOffset: CGPoint?, skin: CaptureSkin, scale: CGFloat) -> Frames {
        let area = bounds.insetBy(dx: CaptureChromeLayout.margin, dy: CaptureChromeLayout.margin)
        let gap = CaptureChromeLayout.selectionGap
        let rowGap = CaptureChromeLayout.gap
        let dx = skin == .glass ? CaptureChromeLayout.glassExpansionInset : 0
        let dy = skin == .glass ? CaptureChromeLayout.glassVerticalInset : 0
        let size = CGSize(width: min(area.width, mainSize.width - 2 * dx), height: min(area.height, mainSize.height - 2 * dy))
        let below = anchor.minY - gap - size.height
        let above = anchor.maxY + gap

        // Reserve space before a drawing tool is selected so opening its options
        // never moves the toolbar under the pointer.
        let secondRow = max(CaptureChromeLayout.optionsSize.height, (optionsSize?.height ?? 0) - 2 * dy) + rowGap
        var origin = CGPoint(x: anchor.maxX - size.width, y: below)
        if let toolbarOffset {
            origin = CGPoint(x: anchor.minX + toolbarOffset.x, y: anchor.minY + toolbarOffset.y)
        } else if below - secondRow >= area.minY {
            origin.y = below
        } else if above + size.height + secondRow <= area.maxY {
            origin.y = above
        } else if below >= area.minY {
            origin.y = below
        } else if above + size.height <= area.maxY {
            origin.y = above
        } else {
            // A tall or full-screen capture has no room above or below. Prefer a
            // free side, then use the inner bottom edge as the capture toolbar does.
            let right = anchor.maxX + gap
            let left = anchor.minX - gap - size.width
            if right + size.width <= area.maxX || left >= area.minX {
                origin.x = right + size.width <= area.maxX ? right : left
                origin.y = anchor.maxY - size.height
            } else {
                origin.y = anchor.minY + gap
            }
        }

        let visible = aligned(CaptureChromeLayout.clamped(CGRect(origin: origin, size: size), in: bounds), scale: scale)
        let main = aligned(visible.insetBy(dx: -dx, dy: -dy), scale: scale)
        guard let optionsSize else { return Frames(main: main, options: nil) }
        let width = min(area.width, optionsSize.width - 2 * dx)
        let height = min(area.height, optionsSize.height - 2 * dy)
        func optionsFrame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            let plate = CGRect(x: x, y: y, width: width, height: height)
            return aligned(plate.insetBy(dx: -dx, dy: -dy), scale: scale)
        }
        let lower = visible.minY - rowGap - height
        let upper = visible.maxY + rowGap
        let candidates = visible.midY > anchor.midY ? [upper, lower] : [lower, upper]
        let x = min(max(area.minX, visible.midX - width / 2), area.maxX - width)
        if let y = candidates.first(where: { $0 >= area.minY && $0 + height <= area.maxY }) {
            return Frames(main: main, options: optionsFrame(x, y))
        }
        // A manually positioned toolbar on a short display may only have space
        // for options to its left or right.
        let sides = [visible.maxX + rowGap, visible.minX - rowGap - width]
        let y = min(max(area.minY, visible.midY - height / 2), area.maxY - height)
        let side = sides.first(where: { $0 >= area.minX && $0 + width <= area.maxX })
        return Frames(main: main, options: side.map { optionsFrame($0, y) })
    }

    static func visibleToolbar(_ frame: CGRect, skin: CaptureSkin) -> CGRect {
        skin == .glass ? frame.insetBy(dx: CaptureChromeLayout.glassExpansionInset, dy: CaptureChromeLayout.glassVerticalInset) : frame
    }

    private static func aligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let scale = max(1, scale)
        let minX = (rect.minX * scale).rounded() / scale
        let minY = (rect.minY * scale).rounded() / scale
        return CGRect(x: minX, y: minY, width: (rect.maxX * scale).rounded() / scale - minX,
                      height: (rect.maxY * scale).rounded() / scale - minY)
    }
}
