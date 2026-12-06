import AppKit
import SwiftUI

private typealias ViewState<Value> = SwiftUI.State<Value>

/// One size control for every annotation dimension: a slider for quick
/// coarse changes and a numeric field for exact values. The slider stays in
/// its range; typed values may go beyond it and keep one decimal place.
/// Both edit the same binding; each drag or typed value is one undo step.
struct AnnotationSizeControl: View {
    let title: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var inputRange: ClosedRange<CGFloat> = AnnotationDefaults.inputRange
    var sliderStep: CGFloat = 1
    var unit = "pt"
    let label: String
    var onAdjustmentEnded: () -> Void = {}
    @ViewState private var editing = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize()
            ControlSlider(value: $value, range: range, step: sliderStep, label: label, onAdjustmentEnded: onAdjustmentEnded)
                .frame(width: 92)
            HStack(spacing: 2) {
                NumericInputField(value: $value, range: inputRange, step: sliderStep, label: "\(label)数值",
                                  editing: $editing, onCommit: onAdjustmentEnded)
                if !unit.isEmpty {
                    Text(unit).font(AppStyle.Fonts.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
            .padding(.leading, 4).padding(.trailing, unit.isEmpty ? 4 : 6)
            .modifier(CaptureNumericFieldSurface(editing: editing))
            .help("可输入任意数值（保留一位小数），回车确认；↑↓ 调整，⇧ 加大步长，⌥ 微调 0.1")
        }
    }
}

struct CaptureNumericFieldSurface: ViewModifier {
    let editing: Bool
    @Environment(\.captureToolbarControls) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: palette.fieldRadius, style: .continuous)
        content.frame(height: 24)
            .background(editing && palette.skin == .system ? Color.primary.opacity(0.02) : palette.field, in: shape)
            .overlay {
                shape.strokeBorder(editing ? palette.accent : palette.edge, lineWidth: editing ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Native text field so typing, IME, Return, Esc and arrow keys behave like
/// macOS; the capture overlay passes keys through while a field editor is active.
struct NumericInputField: NSViewRepresentable {
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var step: CGFloat = 1
    let label: String
    @Binding var editing: Bool
    var onCommit: () -> Void = {}

    static func format(_ value: CGFloat) -> String {
        var text = String(format: "%.1f", Double((value * 10).rounded() / 10))
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
    /// Accepts "3", "0.5", "0,5", "２", optional "pt"; rounds to one decimal and clamps.
    static func parse(_ text: String, range: ClosedRange<CGFloat>) -> CGFloat? {
        let normalized = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let cleaned = normalized.lowercased().replacingOccurrences(of: "pt", with: "")
            .replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let number = Double(cleaned), number.isFinite else { return nil }
        let rounded = (CGFloat(number) * 10).rounded() / 10
        return min(range.upperBound, max(range.lowerBound, rounded))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.cell = CenteredTextFieldCell(textCell: "")
        field.isEditable = true; field.isSelectable = true
        field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: AppStyle.Fonts.compactPointSize, weight: .medium)
        field.cell?.usesSingleLineMode = true; field.cell?.wraps = false; field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        field.setContentHuggingPriority(.required, for: .horizontal)
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        // Never overwrite what the user is typing.
        if field.currentEditor() == nil { field.stringValue = Self.format(value) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: 34, height: 18)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumericInputField
        init(_ parent: NumericInputField) { self.parent = parent }
        func controlTextDidBeginEditing(_ notification: Notification) { parent.editing = true }
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            commit(field.stringValue)
            field.stringValue = NumericInputField.format(parent.value)
            parent.editing = false
        }
        private func commit(_ text: String) {
            if let next = NumericInputField.parse(text, range: parent.range), next != parent.value { parent.value = next }
            parent.onCommit()
        }
        private func finish(_ control: NSControl) {
            guard let window = control.window else { return }
            // Hand focus back to the canvas so Esc and shortcuts keep working.
            if !window.makeFirstResponder(window.contentView) { window.makeFirstResponder(nil) }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                finish(control); return true
            case #selector(NSResponder.cancelOperation(_:)):
                textView.string = NumericInputField.format(parent.value); finish(control); return true
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                let amount = flags.contains(.option) ? 0.1 : parent.step * (flags.contains(.shift) ? 10 : 1)
                let base = NumericInputField.parse(textView.string, range: parent.range) ?? parent.value
                let delta = selector == #selector(NSResponder.moveUp(_:)) ? amount : -amount
                let next = min(parent.range.upperBound, max(parent.range.lowerBound, ((base + delta) * 10).rounded() / 10))
                if next != parent.value { parent.value = next }
                textView.string = NumericInputField.format(next); textView.selectAll(nil)
                return true
            default:
                return false
            }
        }
    }
}

/// Vertically centers single-line text in a field taller than its font.
final class CenteredTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var result = super.drawingRect(forBounds: rect)
        let height = cellSize(forBounds: rect).height
        if height < result.height { result.origin.y = rect.minY + (rect.height - height) / 2; result.size.height = height }
        return result
    }
}
