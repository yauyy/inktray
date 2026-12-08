import SwiftUI

private enum OptionBackdropKey: EnvironmentKey {
    static let defaultValue: (() -> CaptureGlassBackdrop?)? = nil
}

extension EnvironmentValues {
    var captureOptionBackdrop: (() -> CaptureGlassBackdrop?)? {
        get { self[OptionBackdropKey.self] }
        set { self[OptionBackdropKey.self] = newValue }
    }
}

/// A single moving lens sits behind a group of native buttons. Their hit areas and
/// accessibility elements stay still even when the lens travels past a neighbour.
struct CaptureGlassOptionTrack: View {
    var selection: Int?
    var pressed: Int?
    let count: Int
    var axis: Axis = .horizontal
    let cellExtent: CGFloat
    let spacing: CGFloat
    let lensSize: CGSize

    var body: some View {
        let step = cellExtent + spacing
        let target = (pressed ?? selection).flatMap { index -> CGFloat? in
            guard (0..<count).contains(index) else { return nil }
            return cellExtent / 2 + CGFloat(index) * step
        }
        let request = GlassLensRequest(target: target, held: pressed != nil, scrub: nil, generation: 0)
        GlassMotionReader(request: request, stepExtent: step) { position, lift in
            if let position, target != nil {
                CaptureGlassOptionDrawing(restingSize: lensSize, axis: axis, position: position, lift: lift)
            }
        }
    }
}

struct CaptureGlassOptionFace: View {
    let selected: Bool
    let pressed: Bool
    var hovered = false
    var shape: CaptureGlassLens.Shape = .capsule

    var body: some View {
        let request = GlassLensRequest(target: 0, held: pressed, scrub: nil, generation: 0)
        GlassMotionReader(request: request, stepExtent: 1) { _, lift in
            CaptureGlassOptionDrawing(lift: lift, shape: shape)
                .opacity(selected || pressed ? 1 : max(lift, hovered ? 0.48 : 0))
        }
    }
}

private struct CaptureGlassOptionDrawing: View {
    var restingSize: CGSize?
    var axis: Axis = .horizontal
    var position: CGFloat?
    let lift: CGFloat
    var shape: CaptureGlassLens.Shape = .capsule
    @Environment(\.captureOptionBackdrop) private var backdrop
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let center = CGPoint(x: axis == .horizontal ? position ?? size.width / 2 : size.width / 2,
                                 y: axis == .vertical ? position ?? size.height / 2 : size.height / 2)
            let expanded = lensSize(in: size)
            // Give the optical edge room without increasing the button or panel's layout size.
            let bleed: CGFloat = 8
            let origin = geometry.frame(in: .named("capture-option-bar")).origin
            let glass = CaptureGlassLens(dark: scheme == .dark, increasedContrast: contrast == .increased,
                                         reduceTransparency: opaque, backdrop: backdrop, rowOrigin: origin, shape: shape)
            Canvas { context, _ in
                var ink = context
                ink.translateBy(x: bleed, y: bleed)
                let rect = CGRect(x: center.x - expanded.width / 2, y: center.y - expanded.height / 2,
                                  width: expanded.width, height: expanded.height)
                glass.draw(in: ink, rect: rect, lift: lift)
            }
            .padding(-bleed)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func lensSize(in size: CGSize) -> CGSize {
        switch shape {
        case .circle:
            // Scale both axes together so the refraction and rim stay concentric throughout a press.
            let diameter = min(size.width, size.height)
            let raised = CaptureGlassLens.size(CGSize(width: diameter, height: diameter), lift: lift).width
            return CGSize(width: raised, height: raised)
        case .capsule:
            let resting = restingSize ?? CGSize(width: size.width, height: min(size.height, size.width * 0.64))
            return CaptureGlassLens.size(resting, lift: lift, maxWidthGrowth: min(14, resting.height * 0.43))
        }
    }
}

struct CaptureGlassOptionButtonStyle: ButtonStyle {
    var selected = false
    var externalHover: Bool?
    var shape: CaptureGlassLens.Shape = .capsule
    @Environment(\.isEnabled) private var enabled
    @Environment(\.captureToolbarControls) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GlassState private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? palette.accent : Color.primary)
            .scaleEffect(configuration.isPressed && !reduced ? 1.06 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
            .background {
                CaptureGlassOptionFace(selected: selected, pressed: configuration.isPressed,
                                      hovered: enabled && (externalHover ?? hovered), shape: shape)
            }
            .contentShape(Rectangle())
            .onHover { if externalHover == nil { hovered = $0 } }
            .opacity(enabled ? 1 : 0.35)
    }
}
