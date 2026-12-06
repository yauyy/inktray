import AppKit
import SwiftUI

/// One compact slider for every numeric tool option. The native control retains
/// keyboard/VoiceOver tracking; only its appearance is drawn by the application.
struct ControlSlider<Value: BinaryFloatingPoint>: View {
    @Binding var value: Value
    let range: ClosedRange<Value>
    /// A nil step keeps pointer tracking continuous.
    var step: Value? = 1
    let label: String
    /// Called when a drag or key adjustment finishes (one undo boundary).
    var onAdjustmentEnded: () -> Void = {}

    var body: some View {
        SliderControl(value: $value, range: range, step: step, label: label, onAdjustmentEnded: onAdjustmentEnded)
            .frame(height: 24)
    }
}

private struct SliderControl<Value: BinaryFloatingPoint>: NSViewRepresentable {
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value?
    let label: String
    let onAdjustmentEnded: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.captureToolbarControls) private var palette

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> SteppedControlSlider {
        let slider = SteppedControlSlider(frame: CGRect(x: 0, y: 0, width: 80, height: 24))
        slider.cell = ControlSliderCell()
        slider.isVertical = false
        slider.isContinuous = true
        slider.numberOfTickMarks = 0
        slider.allowsTickMarkValuesOnly = false
        // No focus glow: it flashed as a shadow on every press. Keyboard use
        // still works; the filled track and thumb show the current value.
        slider.focusRingType = .none
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return slider
    }
    func updateNSView(_ slider: SteppedControlSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        let keyboardStep = step.map { Double($0) } ?? (slider.maxValue - slider.minValue) / 100
        slider.altIncrementValue = keyboardStep
        slider.valueStep = keyboardStep
        slider.doubleValue = Double(value)
        slider.isEnabled = isEnabled
        slider.setAccessibilityLabel(label)
        slider.onAdjustmentEnded = onAdjustmentEnded
        (slider.cell as? ControlSliderCell)?.palette = palette
        slider.needsDisplay = true
        slider.window?.invalidateCursorRects(for: slider)
    }
    final class Coordinator: NSObject {
        var parent: SliderControl
        init(_ parent: SliderControl) { self.parent = parent }
        @objc func changed(_ sender: NSSlider) {
            let lower = Double(parent.range.lowerBound), upper = Double(parent.range.upperBound)
            var value = sender.doubleValue
            if let step = parent.step {
                // Snap before clamping so an off-step lower bound does not offset every stop.
                let increment = max(Double(step), .ulpOfOne)
                value = (value / increment).rounded() * increment
            }
            let next = min(upper, max(lower, value))
            sender.doubleValue = next
            if parent.value != Value(next) { parent.value = Value(next) }
        }
    }
}

private final class SteppedControlSlider: NSSlider {
    var valueStep: Double = 1
    var onAdjustmentEnded: () -> Void = {}
    // The cell draws a centered 12 pt thumb in a 24 pt input region. Do not
    // inherit AppKit's system-slider alignment offsets or intrinsic height:
    // those describe the system artwork, not this application's artwork.
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event) // Tracks until the mouse is released.
        onAdjustmentEnded()
    }
    private func change(by delta: Double) -> Bool {
        guard isEnabled else { return false }
        doubleValue = min(maxValue, max(minValue, doubleValue + delta))
        needsDisplay = true
        if let action { sendAction(action, to: target) }
        return true
    }
    override func keyDown(with event: NSEvent) {
        let increment = valueStep * (event.modifierFlags.contains(.option) ? 10 : 1)
        switch event.keyCode {
        case 123, 125: _ = change(by: -increment)
        case 124, 126: _ = change(by: increment)
        case 115: _ = change(by: minValue - doubleValue)
        case 119: _ = change(by: maxValue - doubleValue)
        default: super.keyDown(with: event); return
        }
        onAdjustmentEnded()
    }
    override func accessibilityPerformIncrement() -> Bool {
        guard change(by: valueStep) else { return false }
        onAdjustmentEnded(); return true
    }
    override func accessibilityPerformDecrement() -> Bool {
        guard change(by: -valueStep) else { return false }
        onAdjustmentEnded(); return true
    }
}

final class ControlSliderCell: NSSliderCell {
    static let thumbDiameter: CGFloat = 12
    static let trackHeight: CGFloat = 4
    var palette = CaptureToolbarControlPalette.system
    private var track: CGRect {
        let bounds = controlView?.bounds ?? .zero
        return CGRect(x: bounds.minX + Self.thumbDiameter / 2, y: bounds.midY - Self.trackHeight / 2,
                      width: max(0, bounds.width - Self.thumbDiameter), height: Self.trackHeight)
    }
    override func barRect(flipped: Bool) -> NSRect { track }
    override func knobRect(flipped: Bool) -> NSRect {
        let fraction = maxValue > minValue ? min(1, max(0, (doubleValue - minValue) / (maxValue - minValue))) : 0
        return CGRect(x: track.minX + track.width * fraction - Self.thumbDiameter / 2,
                      y: track.midY - Self.thumbDiameter / 2, width: Self.thumbDiameter, height: Self.thumbDiameter)
    }
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let base = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 153/255, green: 166/255, blue: 184/255, alpha: 1)
                : NSColor(srgbRed: 94/255, green: 107/255, blue: 125/255, alpha: 1)
        }
        let rail = palette.skin == .system ? base.withAlphaComponent(isEnabled ? 1 : 0.4)
                                           : NSColor(palette.edge.opacity(isEnabled ? 1 : 0.4))
        rail.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        let fill = CGRect(x: track.minX, y: track.minY, width: max(0, knobRect(flipped: flipped).midX - track.minX), height: track.height)
        NSColor(palette.accent).withAlphaComponent(isEnabled ? 1 : 0.35).setFill()
        NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
    }
    override func drawKnob(_ knobRect: NSRect) {
        let rect = self.knobRect(flipped: controlView?.isFlipped ?? false)
        let opacity = isEnabled ? 1.0 : 0.35
        if palette.skin == .system {
            NSColor(palette.accent).withAlphaComponent(opacity).setFill()
            NSBezierPath(ovalIn: rect).fill()
            return
        }
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: palette.skin == .cat ? 4 : 6, yRadius: palette.skin == .cat ? 4 : 6)
        let light = palette.skin == .cat ? NSColor(red: 1, green: 0.89, blue: 0.71, alpha: 1) : .white
        let shadow = palette.skin == .cat ? NSColor(red: 0.91, green: 0.66, blue: 0.42, alpha: 1)
                                           : NSColor(white: palette.dark ? 0.64 : 0.83, alpha: 1)
        NSGradient(starting: light.withAlphaComponent(opacity), ending: shadow.withAlphaComponent(opacity))?.draw(in: shape, angle: -90)
        NSColor(palette.accent).withAlphaComponent(opacity * (palette.increasedContrast ? 1 : 0.78)).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}
