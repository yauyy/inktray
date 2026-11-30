import AppKit
import SwiftUI

/// Native menu tracking with the same right-hand chevron as the HTML controls.
struct ToolChoiceMenu<Value: Hashable>: View {
    @Binding var value: Value
    let options: [(Value, String)]
    let label: String
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        ToolChoiceControl(value: $value, options: options, label: label, enabled: enabled).frame(height: 24)
    }
}

private struct ToolChoiceControl<Value: Hashable>: NSViewRepresentable {
    @Binding var value: Value
    let options: [(Value, String)]
    let label: String
    let enabled: Bool
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = ToolChoiceButton(frame: .zero, pullsDown: false)
        let cell = ToolChoiceCell(textCell: "", pullsDown: false)
        cell.arrowPosition = .noArrow
        button.cell = cell
        button.isBordered = false
        button.font = .systemFont(ofSize: 11)
        button.target = context.coordinator; button.action = #selector(Coordinator.choose(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = enabled
        let titles = options.map(\.1)
        if button.itemTitles != titles { button.removeAllItems(); button.addItems(withTitles: titles) }
        if let index = options.firstIndex(where: { $0.0 == value }) { button.selectItem(at: index) }
        button.setAccessibilityLabel(label)
        button.needsDisplay = true
        button.window?.invalidateCursorRects(for: button)
    }
    final class Coordinator: NSObject {
        var parent: ToolChoiceControl
        init(_ parent: ToolChoiceControl) { self.parent = parent }
        @objc func choose(_ sender: NSPopUpButton) {
            guard parent.options.indices.contains(sender.indexOfSelectedItem) else { return }
            parent.value = parent.options[sender.indexOfSelectedItem].0
        }
    }
}

private final class ToolChoiceButton: NSPopUpButton {
    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

private final class ToolChoiceCell: NSPopUpButtonCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.09 : 0.045).setFill()
        NSBezierPath(roundedRect: cellFrame, xRadius: 5, yRadius: 5).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.75)
        ]
        let text = title as NSString
        let height = text.size(withAttributes: attributes).height
        text.draw(in: CGRect(x: cellFrame.minX + 8, y: cellFrame.midY - height / 2,
                             width: max(0, cellFrame.width - 32), height: height), withAttributes: attributes)
        InterfaceIcons.image(symbol: "chevron.down", size: 12, color: .labelColor)
            .draw(in: CGRect(x: cellFrame.maxX - 20, y: cellFrame.midY - 6, width: 12, height: 12),
                  from: .zero, operation: .sourceOver, fraction: 0.75, respectFlipped: true, hints: nil)
    }
}
