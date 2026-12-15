import SwiftUI

struct CaptureSideControl: Identifiable {
    let id: CaptureSideToolbarItem
    let title: String
    var role: CaptureButtonRole = .action
    var selected: Bool { role.isSelected }
    var enabled = true
    let action: () -> Void
}

/// Side actions share one travelling lens, while switches can remain selected independently.
struct CaptureGlassSideRail: View {
    let controls: [CaptureSideControl]
    @GlassState private var hovered: CaptureSideToolbarItem?
    let backdrop: (() -> CaptureGlassBackdrop?)?
    @GlassState private var target: CaptureSideToolbarItem?
    @GlassState private var origin: CaptureSideToolbarItem?
    @GlassState private var pressed: CaptureSideToolbarItem?
    @GlassState private var activation = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    private let diameter = CaptureChromeLayout.sideButtonSize
    private var step: CGFloat { diameter + CaptureChromeLayout.gap }

    var body: some View {
        VStack(spacing: CaptureChromeLayout.gap) {
            ForEach(controls) { control in
                Button {
                    if pressed != control.id { begin(control.id) }
                    pressed = nil
                    activation &+= 1
                    control.action()
                } label: {
                    Color.clear.frame(width: diameter, height: diameter)
                }
                .buttonStyle(GlassSideInputStyle { down in
                    if down { begin(control.id) }
                    else if pressed == control.id { pressed = nil }
                })
                .onToolbarHover { inside in
                    if inside { hovered = control.id }
                    else if hovered == control.id { hovered = nil }
                }
                .interactivePointer()
                .appControlFocus(radius: diameter / 2)
                .disabled(!control.enabled)
                .help(control.title)
                .accessibilityLabel(control.title)
                .accessibilityAddTraits(control.selected ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { GeometryReader { geometry in glass(in: geometry.size) } }
    }

    private func begin(_ item: CaptureSideToolbarItem) {
        let selected = controls.filter(\.selected)
        origin = selected.first(where: { $0.id == target })?.id ?? selected.first?.id ?? item
        target = item
        pressed = item
    }

    private func glass(in size: CGSize) -> some View {
        let rail = CaptureChromeLayout.visibleSideToolbar(CGRect(origin: .zero, size: size), skin: .glass)
        let firstY = rail.midY - CGFloat(controls.count - 1) * step / 2
        let centers = Dictionary(uniqueKeysWithValues: controls.enumerated().map {
            ($0.element.id, firstY + CGFloat($0.offset) * step)
        })
        let request = GlassLensRequest(target: target.flatMap { centers[$0] }, held: pressed != nil, scrub: nil,
                                       generation: 0, activation: activation, startingPoint: origin.flatMap { centers[$0] })
        let dark = scheme == .dark
        let glass = CaptureGlassLens(dark: dark, increasedContrast: contrast == .increased, reduceTransparency: opaque,
                                     backdrop: backdrop, shape: .circle)
        return GlassMotionReader(request: request, stepExtent: step) { position, lift, plateLift, _ in
            let spread = min(CaptureChromeLayout.glassSideInset.height, rail.height * 0.02) * plateLift
            let scale = 1 + 2 * spread / max(1, rail.height)
            ZStack {
                CaptureGlassPlate(shape: Capsule())
                    .frame(width: rail.width + 1.6 * plateLift, height: rail.height + 2 * spread)
                Canvas { context, _ in
                    func scaledY(_ y: CGFloat) -> CGFloat { rail.midY + (y - rail.midY) * scale }
                    let traveling = pressed != nil || lift > 0.001
                    let lens = (traveling ? position : nil).map {
                        let raised = CaptureGlassLens.size(CGSize(width: diameter, height: diameter), lift: lift).width
                        return circle(center: CGPoint(x: rail.midX, y: scaledY($0)), diameter: raised)
                    }
                    var outside = context
                    if let lens {
                        var mask = Path(CGRect(origin: .zero, size: size))
                        mask.addPath(glass.shape.path(in: lens))
                        outside.clip(to: mask, style: FillStyle(eoFill: true))
                    }
                    for control in controls {
                        guard let y = centers[control.id] else { continue }
                        let center = CGPoint(x: rail.midX, y: scaledY(y))
                        var ink = outside
                        ink.opacity = control.enabled || control.selected ? 1 : 0.35
                        let isDestination = lens != nil && target == control.id
                        let selected = control.selected && !isDestination
                        if selected || (hovered == control.id && control.enabled && !traveling) {
                            var fill = ink
                            fill.opacity = selected ? 1 : 0.48
                            glass.draw(in: fill, rect: circle(center: center, diameter: diameter), lift: 0)
                        }
                        if let glyph = context.resolveSymbol(id: Glyph(item: control.id, lit: selected)) { ink.draw(glyph, at: center) }
                    }
                    guard let lens else { return }
                    glass.draw(in: context, rect: lens, lift: lift) { clipped, zoom in
                        for control in controls {
                            guard let y = centers[control.id].map(scaledY), abs(y - lens.midY) < lens.height / 2 + AppStyle.Size.icon,
                                  let glyph = context.resolveSymbol(id: Glyph(item: control.id, lit: true)) else { continue }
                            var ink = clipped
                            ink.opacity = control.enabled || control.selected ? 1 : 0.35
                            let factor = CaptureGlassLens.glyphScale(offset: y - lens.midY, radius: lens.height / 2, zoom: zoom)
                            ink.translateBy(x: rail.midX, y: y)
                            ink.scaleBy(x: factor, y: factor)
                            ink.draw(glyph, at: .zero)
                        }
                    }
                } symbols: {
                    ForEach(controls) { control in
                        CaptureSkinGlyph(symbol: control.id.symbol)
                            .foregroundStyle(dark ? Color.white : .black)
                            .tag(Glyph(item: control.id, lit: false))
                        CaptureSkinGlyph(symbol: control.id.symbol)
                            .foregroundStyle(CaptureGlassPalette.selectedInk(dark: dark, increasedContrast: contrast == .increased))
                            .tag(Glyph(item: control.id, lit: true))
                    }
                }
            }
        }
    }

    private func circle(center: CGPoint, diameter: CGFloat) -> CGRect {
        CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
    }

    private struct Glyph: Hashable {
        let item: CaptureSideToolbarItem
        let lit: Bool
    }
}

private struct GlassSideInputStyle: ButtonStyle {
    let didChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { _, pressed in didChange(pressed) }
    }
}
