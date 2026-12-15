import SwiftUI

struct GlassLensRequest: Equatable {
    let target: CGFloat?
    let held: Bool
    let scrub: CGFloat?
    let generation: Int
    var activation: Int = 0
    var startingPoint: CGFloat?
}

/// The slide and the optical lift have separate clocks. Releasing the mouse can schedule
/// the landing without ever restarting the slide or lifting the glass a second time.
private struct GlassSlide {
    let origin: CGFloat, target: CGFloat, velocity: CGFloat
    let began: TimeInterval, duration: TimeInterval

    static let settle = 0.085

    func position(at time: TimeInterval) -> (x: CGFloat, velocity: CGFloat) {
        let elapsed = max(0, time - began)
        let overshoot = min(2.8, abs(target - origin) * 0.018) * (target >= origin ? 1 : -1)
        if elapsed >= duration {
            let u = min(1, (elapsed - duration) / Self.settle)
            return (target + overshoot * (1 - u * u * (3 - 2 * u)), -overshoot * 6 * u * (1 - u) / Self.settle)
        }
        let u = elapsed / duration, remaining = 1 - u
        // A Hermite curve preserves the velocity of an interrupted slide and arrives at rest.
        let delta = target + overshoot - origin
        let distance = delta * (1 - pow(remaining, 3) * (1 + 3 * u))
        let carry = velocity * duration * u * pow(remaining, 3)
        let speed = delta / duration * 12 * u * remaining * remaining
            + velocity * remaining * remaining * (1 - 4 * u)
        return (origin + distance + carry, speed)
    }
}

struct CaptureGlassLift: Equatable {
    let raisedAt: TimeInterval
    let initialLift: CGFloat
    var landsAt: TimeInterval?

    private static let rise = 0.095, fall = 0.20

    mutating func releasePlate(at time: TimeInterval) {
        landsAt = max(raisedAt + Self.rise, time)
    }

    func value(at time: TimeInterval) -> CGFloat {
        func smooth(_ elapsed: TimeInterval, over duration: TimeInterval) -> CGFloat {
            let u = min(1, max(0, elapsed / duration))
            return u * u * (3 - 2 * u)
        }
        let raised = initialLift + (1 - initialLift) * smooth(time - raisedAt, over: Self.rise)
        return raised * (1 - (landsAt.map { smooth(time - $0, over: Self.fall) } ?? 0))
    }

    var lastFrame: TimeInterval {
        landsAt.map { $0 + Self.fall } ?? raisedAt + Self.rise
    }
}

private struct GlassMotion {
    var slide: GlassSlide
    var lift: CaptureGlassLift
    var plate: CaptureGlassLift
    var earliestLanding: TimeInterval
    var stretch: CGFloat = 0

    // The lens rounds out again even if the pointer stops without releasing.
    func stretch(at time: TimeInterval) -> CGFloat {
        let t = min(1, max(0, (time - slide.began - 0.025) / 0.15))
        return stretch * (1 - t * t * (3 - 2 * t))
    }

    var lastFrame: TimeInterval {
        max(slide.began + slide.duration + GlassSlide.settle, lift.lastFrame)
    }
}

/// All glass controls share the same press, travel and landing clock, including interrupted gestures.
struct GlassMotionReader<Content: View>: View {
    let request: GlassLensRequest
    let stepExtent: CGFloat
    @ViewBuilder var content: (CGFloat?, CGFloat, CGFloat, CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GlassState private var motion: GlassMotion?
    @GlassState private var animating = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 90, paused: !animating || reduced)) { _ in
            let time = now
            let x = request.scrub ?? (reduced ? nil : motion?.slide.position(at: time).x) ?? request.target
            content(x, reduced ? 0 : motion?.lift.value(at: time) ?? 0,
                    reduced ? 0 : motion?.plate.value(at: time) ?? 0,
                    reduced ? 0 : motion?.stretch(at: time) ?? 0)
        }
        .preference(key: CaptureGlassLiftPreference.self, value: motion.map { [$0.plate] } ?? [])
        .onChange(of: request, initial: true) { old, next in retarget(from: old, to: next) }
        .onChange(of: reduced) { _, _ in motion = nil; animating = false }
        .task(id: motion?.lastFrame) {
            guard let lastFrame = motion?.lastFrame else { return }
            try? await Task.sleep(for: .seconds(max(0, lastFrame - now) + 0.035))
            if !Task.isCancelled { animating = false }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func retarget(from old: GlassLensRequest, to next: GlassLensRequest) {
        guard !reduced, let target = next.scrub ?? next.target else { motion = nil; animating = false; return }
        guard old != next else { return }
        let time = now
        let current = motion.flatMap { motion in
            next.startingPoint == nil || old.held || time < motion.lastFrame ? motion.slide.position(at: time) : nil
        }
        let x = old.scrub ?? current?.x ?? next.startingPoint ?? old.target ?? target
        let velocity = old.scrub == nil ? current?.velocity ?? 0 : 0
        let steps = min(4, abs(target - x) / stepExtent)
        let duration = 0.158 + 0.037 * steps
        let slide = GlassSlide(origin: x, target: target, velocity: velocity, began: time, duration: duration)
        // A native button can deliver both pointer events before SwiftUI renders a
        // held frame. Its activation still starts the same lift and landing.
        let completedBetweenFrames = !old.held && !next.held && old.activation != next.activation
        let isNewPress = old.generation != next.generation || (!old.held && next.held) || completedBetweenFrames
        let programmaticSelection = !old.held && !next.held && old.target != next.target && old.target != nil
        var nextMotion: GlassMotion
        if isNewPress || programmaticSelection || (motion == nil && next.held) {
            let holdUntil = time + duration + 0.065 + 0.008 * steps
            let lift = CaptureGlassLift(raisedAt: time, initialLift: motion?.lift.value(at: time) ?? 0,
                                        landsAt: next.held ? nil : holdUntil)
            var plate = CaptureGlassLift(raisedAt: time, initialLift: motion?.plate.value(at: time) ?? 0)
            if !next.held { plate.releasePlate(at: time) }
            nextMotion = GlassMotion(slide: slide, lift: lift, plate: plate, earliestLanding: holdUntil)
        } else if var active = motion {
            if active.slide.target != target || old.scrub != nil {
                let previous = active.stretch(at: time)
                if next.scrub != nil {
                    let dt = max(1 / 120.0, time - active.slide.began)
                    let speed = min(1, steps / dt / 10)
                    active.stretch = previous + (speed - previous) * (1 - exp(-dt / 0.045))
                } else {
                    active.stretch = previous
                }
                active.slide = slide
            }
            if old.held && !next.held {
                // Scrubbing presents the pointer position directly. Release carries that actual
                // position into the last snap, even if a slow drag outlasted the press animation.
                let snapEnd = old.scrub != nil && steps > 0.12 ? time + duration : time
                active.lift.landsAt = max(snapEnd, time, active.earliestLanding)
                // Release the plate as the lens finishes its journey to the target tool.
                active.plate.releasePlate(at: time)
            }
            nextMotion = active
        } else {
            return
        }
        motion = nextMotion
        animating = true
    }

}

struct CaptureGlassLens {
    enum Shape {
        case capsule, circle

        func path(in rect: CGRect) -> Path {
            switch self {
            case .capsule: Path(roundedRect: rect, cornerRadius: rect.height / 2)
            case .circle: Path(ellipseIn: rect)
            }
        }
    }

    let dark: Bool
    let increasedContrast: Bool
    let reduceTransparency: Bool
    var backdrop: (() -> CaptureGlassBackdrop?)?
    var rowOrigin: CGPoint = .zero
    var shape: Shape = .capsule

    static func size(_ resting: CGSize, lift: CGFloat, maxWidthGrowth: CGFloat = .infinity) -> CGSize {
        CGSize(width: resting.width + min(maxWidthGrowth, resting.width * 0.255) * lift,
               height: resting.height * (1 + 0.32 * lift))
    }

    // Refraction bends the scene, but zooming an entire icon about the centre of
    // the lens would push it through the edge when dragging between two tools.
    static func glyphScale(offset: CGFloat, radius: CGFloat, zoom: CGFloat) -> CGFloat {
        let t = min(1, max(0, (radius - abs(offset)) / 10))
        return 1 + (zoom - 1) * t * t * (3 - 2 * t)
    }

    func draw(in context: GraphicsContext, rect lens: CGRect, lift: CGFloat,
              drawContent: (GraphicsContext, CGFloat) -> Void = { _, _ in }) {
        let hull = shape.path(in: lens)
        let fog = CaptureGlassPalette.restingFill(dark: dark, increasedContrast: increasedContrast)
        var inside = context
        inside.clip(to: hull)
        if lift <= 0.001 || reduceTransparency || increasedContrast {
            context.fill(hull, with: .color(fog))
            drawContent(inside, 1 + 0.22 * lift)
            return
        }

        // A contact shadow belongs outside the lens. Clipping the centre also
        // keeps its tint independent of the strength of the shadow.
        var shadow = context
        shadow.clip(to: hull, options: .inverse)
        shadow.opacity *= lift
        let scale = lens.height / 44
        shadow.addFilter(.shadow(color: .black.opacity(dark ? 0.48 : 0.28),
                                 radius: 3 * scale, y: 2.1 * scale, options: .shadowOnly))
        shadow.fill(hull, with: .color(.white))

        let center = CGPoint(x: lens.midX, y: lens.midY)
        let top = CGPoint(x: center.x, y: lens.minY)
        let bottom = CGPoint(x: center.x, y: lens.maxY)
        if let sample = backdrop?() {
            let photo = context.resolve(Image(decorative: sample.image, scale: 1))
            let anchor = CGPoint(x: sample.toolbarOrigin.x + rowOrigin.x + center.x,
                                 y: sample.toolbarOrigin.y + rowOrigin.y + center.y)
            func sampleRect(_ x: CGFloat, _ y: CGFloat) -> CGRect {
                CGRect(x: center.x - anchor.x * x, y: center.y - anchor.y * y,
                       width: sample.canvasSize.width * x, height: sample.canvasSize.height * y)
            }
            var refraction = inside
            refraction.addFilter(.saturation(1.55))
            var scene = refraction
            scene.opacity *= (dark ? 0.22 : 0.32) * lift
            let zoom = 1 + 0.12 * lift
            scene.draw(photo, in: sampleRect(zoom, zoom))
            // The curved edge pulls in the scene just outside the toolbar.
            // Feather its inner boundary to avoid a second outline.
            var edge = refraction
            edge.opacity *= (dark ? 0.46 : 0.70) * lift
            edge.clipToLayer { mask in
                mask.addFilter(.blur(radius: 1.1 * scale))
                let curve = Gradient(colors: [.white, .white.opacity(0.34), .white])
                mask.stroke(hull, with: .linearGradient(curve, startPoint: top, endPoint: bottom),
                            lineWidth: 9 * scale * lift)
            }
            edge.draw(photo, in: sampleRect(1 - 0.18 * lift, 1 - 0.36 * lift))
        }

        // Always retain the selection above the refracted scene. Without this
        // layer a white window or a dark canvas can erase a fully raised lens.
        context.fill(hull, with: .color(fog.opacity(1 - (dark ? 0.17 : 0.60) * lift)))
        var light = context
        light.opacity *= lift
        let wash = Gradient(colors: dark
            ? [.white.opacity(0.10), .black.opacity(0.10), .white.opacity(0.02)]
            : [.white.opacity(0.23), .white.opacity(0.12), .white.opacity(0.20)])
        light.fill(hull, with: .linearGradient(wash, startPoint: top, endPoint: bottom))
        var shade = inside
        shade.addFilter(.shadow(color: .black.opacity(0.19 * lift), radius: 2.8 * scale,
                                y: 2.5 * scale, options: .shadowOnly))
        var outside = Path(lens.insetBy(dx: -14 * scale, dy: -14 * scale))
        outside.addPath(hull)
        shade.fill(outside, with: .color(.white), style: FillStyle(eoFill: true))
        drawContent(inside, 1 + 0.22 * lift)

        // A pair of short reflections on opposite shoulders fades to clear
        // instead of tracing the entire outline with a bright stroke.
        let width: CGFloat = 0.75
        let edge = shape.path(in: lens.insetBy(dx: width / 2, dy: width / 2))
        let glint = Color.white.opacity(dark ? 0.44 : 0.60)
        let rim = Gradient(colors: [glint, .cyan.opacity(0.12), .black.opacity(0.23), .clear, glint.opacity(0.8),
                                    .orange.opacity(0.12), .black.opacity(0.21), .clear, glint])
        light.stroke(edge, with: .conicGradient(rim, center: center, angle: .degrees(-144)), lineWidth: width)
    }
}
