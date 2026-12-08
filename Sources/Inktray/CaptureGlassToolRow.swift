import AppKit
import SwiftUI

typealias GlassState<Value> = SwiftUI.State<Value>

struct CaptureGlassBackdrop {
    let image: CGImage
    let canvasSize: CGSize
    let toolbarOrigin: CGPoint
}

/// Reordered toolbars can have several drawing runs sharing one glass plate.
enum CaptureGlassLiftPreference: PreferenceKey {
    static let defaultValue: [CaptureGlassLift] = []
    static func reduce(value: inout [CaptureGlassLift], nextValue: () -> [CaptureGlassLift]) {
        value.append(contentsOf: nextValue())
    }
}

struct CaptureGlassToolRow: View {
    let items: [CaptureMainToolbarItem]
    let cellWidth: CGFloat
    let scale: CGFloat
    let selected: CaptureMainToolbarItem?
    let ellipse: Bool
    var backdrop: (() -> CaptureGlassBackdrop?)?
    let choose: (CaptureMainToolbarItem) -> Void
    let chooseShape: (MarkTool) -> Void
    @GlassState private var pressed: CaptureMainToolbarItem?
    @GlassState private var scrubX: CGFloat?
    @GlassState private var pressGeneration = 0
    @GlassState private var rowSpace = UUID()

    // Track the slide in resting points. Widening the hit cells must not issue a
    // new slide request or restart its landing as the outer plate expands.
    private var centers: [CaptureMainToolbarItem: CGFloat] {
        var result: [CaptureMainToolbarItem: CGFloat] = [:]
        var x = cellWidth / 2
        for item in items {
            result[item] = x
            x += cellWidth + 2 + (item == .shape ? 10 : 0)
        }
        return result
    }

    var body: some View {
        HStack(spacing: 2 * scale) {
            ForEach(items) { item in
                if item == .shape {
                    HStack(spacing: -2 * scale) {
                        hit(item)
                        CaptureToolbarMenu(title: "选择形状") {
                            Button("矩形") { chooseShape(.rectangle) }
                            Button("椭圆") { chooseShape(.ellipse) }
                        } label: {
                            Color.clear.frame(width: 12, height: 28).contentShape(Rectangle())
                        }
                        .frame(width: 12 * scale)
                    }
                    .frame(width: (cellWidth + 10) * scale)
                } else { hit(item) }
            }
        }
        .frame(height: 46)
        .overlay {
            GeometryReader { geometry in
                let positions = centers
                let target = (pressed ?? selected).flatMap { positions[$0] }
                let request = GlassLensRequest(target: target, held: pressed != nil, scrub: scrubX, generation: pressGeneration)
                GlassToolDisplay(items: items, centers: positions, disclosureX: positions[.shape].map { $0 + cellWidth / 2 + 4 },
                                 ellipse: ellipse, request: request, scale: scale,
                                 cellWidth: cellWidth, rowOrigin: geometry.frame(in: .named("capture-glass-bar")).origin,
                                 backdrop: backdrop)
            }.allowsHitTesting(false)
        }
    }

    private func hit(_ item: CaptureMainToolbarItem) -> some View {
        GlassSegmentInput(item: item, row: rowSpace, items: items, selected: selected == item,
                          press: { pressed = item; pressGeneration &+= 1 }, drag: { delta in
            guard abs(delta) > 3 || scrubX != nil, let origin = centers[item],
                  let low = centers.values.min(), let high = centers.values.max() else { return }
            scrubX = min(max(origin + delta / scale, low), high)
        }, release: { inside in
            let nearest = scrubX.flatMap { x in centers.min(by: { abs($0.value - x) < abs($1.value - x) })?.key }
            pressed = nil; scrubX = nil
            if inside { choose(nearest ?? item) }
        }, activate: { choose(item) })
        .frame(width: cellWidth * scale, height: 40)
    }
}

/// A real responder keeps keyboard and accessibility focus on the same tool. Pointer selection
/// never shows the rectangular focus effect applied to a SwiftUI Color hit target.
private struct GlassSegmentInput: NSViewRepresentable {
    let item: CaptureMainToolbarItem, row: UUID, items: [CaptureMainToolbarItem], selected: Bool
    let press: () -> Void, drag: (CGFloat) -> Void, release: (Bool) -> Void, activate: () -> Void

    func makeNSView(context: Context) -> SegmentView { SegmentView() }
    func updateNSView(_ view: SegmentView, context: Context) {
        view.input = self
        view.setAccessibilityElement(true); view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier("capture-glass-tool-" + item.rawValue)
        view.setAccessibilityLabel(item.title); view.setAccessibilitySelected(selected)
        view.toolTip = item == .colorPicker && selected ? "取消取色" : item.title
    }

    final class SegmentView: NSView {
        var input: GlassSegmentInput?
        private var pressFraction: CGFloat?
        private var keyboardFocus = false
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { super.resetCursorRects(); addCursorRect(bounds, cursor: .pointingHand) }
        override func mouseDown(with event: NSEvent) {
            pressFraction = convert(event.locationInWindow, from: nil).x / max(1, bounds.width)
            keyboardFocus = false; needsDisplay = true
            window?.makeFirstResponder(self)
            input?.press()
        }
        override func mouseDragged(with event: NSEvent) {
            if let pressFraction { input?.drag(convert(event.locationInWindow, from: nil).x - pressFraction * bounds.width) }
        }
        override func mouseUp(with event: NSEvent) {
            guard pressFraction != nil else { return }
            pressFraction = nil
            let y = convert(event.locationInWindow, from: nil).y
            input?.release(y >= -10 && y <= bounds.height + 10)
        }
        override func becomeFirstResponder() -> Bool {
            keyboardFocus = pressFraction == nil; needsDisplay = true
            return super.becomeFirstResponder()
        }
        override func resignFirstResponder() -> Bool { keyboardFocus = false; needsDisplay = true; return super.resignFirstResponder() }
        override func accessibilityPerformPress() -> Bool { input?.activate(); return input != nil }
        override func setAccessibilityFocused(_ focused: Bool) {
            if focused { window?.makeFirstResponder(self); keyboardFocus = true; needsDisplay = true }
            else { super.setAccessibilityFocused(false) }
        }
        override func keyDown(with event: NSEvent) {
            guard let input, event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { super.keyDown(with: event); return }
            switch event.keyCode {
            case 36, 49, 76:
                keyboardFocus = true; needsDisplay = true; input.activate()
            case 123, 124:
                guard let index = input.items.firstIndex(of: input.item), let root = window?.contentView else { return }
                let next = input.items[(index + (event.keyCode == 123 ? -1 : 1) + input.items.count) % input.items.count]
                var pending = [root]
                while let view = pending.popLast() {
                    if let target = view as? SegmentView, target.input?.row == input.row, target.input?.item == next {
                        window?.makeFirstResponder(target); target.keyboardFocus = true; target.needsDisplay = true
                        target.scrollToVisible(target.bounds); target.input?.activate(); return
                    }
                    pending.append(contentsOf: view.subviews)
                }
            default: super.keyDown(with: event)
            }
        }
        override func draw(_ dirtyRect: NSRect) {
            guard keyboardFocus, window?.firstResponder === self else { return }
            let rect = bounds.insetBy(dx: 1, dy: 1.5)
            NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.75).setStroke()
            let ring = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
            ring.lineWidth = 1; ring.stroke()
        }
    }
}

private struct GlassToolDisplay: View {
    let items: [CaptureMainToolbarItem], centers: [CaptureMainToolbarItem: CGFloat], disclosureX: CGFloat?
    let ellipse: Bool, request: GlassLensRequest, scale: CGFloat, cellWidth: CGFloat, rowOrigin: CGPoint
    let backdrop: (() -> CaptureGlassBackdrop?)?
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var accent: Color { CaptureGlassPalette.selectedInk(dark: scheme == .dark, increasedContrast: contrast == .increased) }
    private let bleed: CGFloat = 16

    var body: some View {
        GlassMotionReader(request: request, stepExtent: cellWidth + 2) { x, lift, _ in
            Canvas { context, size in
                var row = context
                row.translateBy(x: bleed, y: 0)
                let area = CGRect(x: -bleed, y: 0, width: size.width, height: size.height)
                let rect = (request.target == nil ? nil : x).map { center -> CGRect in
                    let size = CaptureGlassLens.size(CGSize(width: cellWidth + 8, height: cellWidth >= 46 ? 34 : 29), lift: lift)
                    return CGRect(origin: CGPoint(x: center * scale - size.width / 2, y: area.midY - size.height / 2), size: size)
                }
                drawTools(row, in: area, lens: rect, lift: lift)
            } symbols: {
                ForEach(items) { item in
                    let symbol = item == .shape && ellipse ? "circle" : item.symbol
                    CaptureSkinGlyph(symbol: symbol).foregroundStyle(scheme == .dark ? Color.white : .black).tag(item.rawValue)
                    CaptureSkinGlyph(symbol: symbol).foregroundStyle(accent).tag(item.rawValue + "-lit")
                }
                if disclosureX != nil {
                    CaptureSkinGlyph(symbol: "chevron.down", size: 12).foregroundStyle(.primary.opacity(0.75)).tag("disclosure")
                    CaptureSkinGlyph(symbol: "chevron.down", size: 12).foregroundStyle(accent).tag("disclosure-lit")
                }
            }
        }
        .padding(.horizontal, -bleed)
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func capsule(_ rect: CGRect) -> Path { Path(roundedRect: rect, cornerRadius: rect.height / 2) }

    private func drawTools(_ context: GraphicsContext, in area: CGRect, lens: CGRect?, lift: CGFloat) {
        var outer = context
        if let lens {
            var mask = Path(area)
            mask.addPath(capsule(lens))
            outer.clip(to: mask, style: FillStyle(eoFill: true))
        }
        func drawGlyphs(_ graphics: GraphicsContext, lit: Bool, zoom: CGFloat = 1) {
            func glyph(_ key: String, at restingX: CGFloat) {
                let x = restingX * scale
                if lit, let lens, abs(x - lens.midX) > lens.width / 2 + 14 { return }
                guard let symbol = context.resolveSymbol(id: lit ? key + "-lit" : key) else { return }
                var ink = graphics
                let shift = lit ? (x - (lens?.midX ?? x)) * (zoom - 1) : 0
                ink.translateBy(x: x + shift, y: area.midY)
                ink.scaleBy(x: zoom, y: zoom)
                ink.draw(symbol, at: .zero)
            }
            for item in items {
                if let x = centers[item] { glyph(item.rawValue, at: x) }
            }
            if let disclosureX { glyph("disclosure", at: disclosureX) }
        }
        drawGlyphs(outer, lit: false)
        guard let lens else { return }

        let glass = CaptureGlassLens(dark: scheme == .dark, increasedContrast: contrast == .increased,
                                    reduceTransparency: opaque, backdrop: backdrop, rowOrigin: rowOrigin)
        glass.draw(in: context, rect: lens, lift: lift) { drawGlyphs($0, lit: true, zoom: $1) }
    }
}
