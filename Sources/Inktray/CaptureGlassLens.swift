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

    var lastFrame: TimeInterval {
        max(slide.began + slide.duration + GlassSlide.settle, lift.lastFrame)
    }
}

/// All glass controls share the same press, travel and landing clock, including interrupted gestures.
struct GlassMotionReader<Content: View>: View {
    let request: GlassLensRequest
    let stepExtent: CGFloat
    @ViewBuilder var content: (CGFloat?, CGFloat, CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GlassState private var motion: GlassMotion?
    @GlassState private var animating = false
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 90, paused: !animating || reduced)) { _ in
            let time = now
            let x = request.scrub ?? (reduced ? nil : motion?.slide.position(at: time).x) ?? request.target
            content(x, reduced ? 0 : motion?.lift.value(at: time) ?? 0,
                    reduced ? 0 : motion?.plate.value(at: time) ?? 0)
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
            if active.slide.target != target || old.scrub != nil { active.slide = slide }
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

    func draw(in context: GraphicsContext, rect lens: CGRect, lift: CGFloat,
              drawContent: (GraphicsContext, CGFloat) -> Void = { _, _ in }) {
        let hull = shape.path(in: lens)
        let fog = CaptureGlassPalette.restingFill(dark: dark, increasedContrast: increasedContrast)
        let solid = reduceTransparency || increasedContrast
        context.fill(hull, with: .color(fog.opacity(solid ? 1 : 1 - lift)))
        if lift <= 0.001 || solid {
            var inside = context
            inside.clip(to: hull)
            drawContent(inside, 1 + 0.22 * lift)
            return
        }

        // Each ring samples a different part of the same captured desktop and glyph layer.
        // Stronger refraction near the curved rim makes a crossing symbol bend at the edge.
        let sample = backdrop?()
        let photo = sample.map { context.resolve(Image(decorative: $0.image, scale: 1)) }
        let bevel = lift * lens.height / 44
        let bands = [(outer: 0.0, inner: 1.2 * bevel, zoom: 1.56),
                     (outer: 1.2 * bevel, inner: 3.3 * bevel, zoom: 1.36),
                     (outer: 3.3 * bevel, inner: 0, zoom: 1.22)]
        for band in bands {
            var shell = shape.path(in: lens.insetBy(dx: band.outer, dy: band.outer))
            if band.inner > 0 { shell.addPath(shape.path(in: lens.insetBy(dx: band.inner, dy: band.inner))) }
            var glass = context
            glass.clip(to: shell, style: FillStyle(eoFill: true))
            let zoom = 1 + (band.zoom - 1) * lift
            if let sample, let photo {
                let anchor = CGPoint(x: sample.toolbarOrigin.x + rowOrigin.x + lens.midX,
                                     y: sample.toolbarOrigin.y + rowOrigin.y + lens.midY)
                let dest = CGRect(x: lens.midX - anchor.x * zoom, y: lens.midY - anchor.y * zoom,
                                  width: sample.canvasSize.width * zoom, height: sample.canvasSize.height * zoom)
                var scene = glass
                scene.opacity = (band.inner == 0 ? 0.53 : 0.72) * lift
                scene.draw(photo, in: dest)
            }
            let tint = (dark ? Color.black : .white).opacity((dark ? 0.22 : 0.26) * lift)
            glass.fill(hull, with: .color(tint))
            drawContent(glass, zoom)
        }

        // A dark lower reflection and a narrow highlight give clear glass a visible edge
        // on both white windows and detailed photographs, while leaving its center clear.
        let edge = shape.path(in: lens.insetBy(dx: 0.55, dy: 0.55))
        let rim = Gradient(colors: [.white.opacity(0.90), .white.opacity(0.14), .black.opacity(0.25),
                                    .white.opacity(0.78), .black.opacity(0.16), .white.opacity(0.90)])
        var light = context
        light.opacity = lift
        light.stroke(edge, with: .conicGradient(rim, center: CGPoint(x: lens.midX, y: lens.midY), angle: .degrees(-55)), lineWidth: 1.1)
        let inner = shape.path(in: lens.insetBy(dx: 2.4 * bevel, dy: 2.4 * bevel))
        light.stroke(inner, with: .linearGradient(Gradient(colors: [.white.opacity(0.40), .clear, .black.opacity(0.13)]),
                                                  startPoint: lens.origin, endPoint: CGPoint(x: lens.midX, y: lens.maxY)), lineWidth: 0.8)
    }
}
