import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ToolChoiceMenu<Value: Hashable>: View {
    @Binding var value: Value
    let options: [(Value, String)]
    let label: String
    @Environment(\.isEnabled) private var enabled
    @Environment(\.captureToolbarSkin) private var skin
    var body: some View {
        Group {
            if skin == .glass {
                GlassToolChoice(value: $value, options: options, label: label)
            } else {
                ToolChoiceControl(value: $value, options: options, label: label, enabled: enabled)
            }
        }.frame(height: 24)
    }
}

private typealias GlassChoiceState<Value> = SwiftUI.State<Value>

private struct GlassToolChoice<Value: Hashable>: View {
    @Binding var value: Value
    let options: [(Value, String)]
    let label: String
    @Environment(\.captureToolbarControls) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @GlassChoiceState private var open = false
    @GlassChoiceState private var keyboardIndex: Int?
    @GlassChoiceState private var hovered: Int?
    private var highlighted: Int? { pressed ?? hovered ?? keyboardIndex ?? selectedIndex }
    @GlassChoiceState private var pressed: Int?
    @GlassChoiceState private var committing = false
    private let rowHeight: CGFloat = 28
    private let listWidth: CGFloat = 116

    private var selectedIndex: Int? { options.firstIndex { $0.0 == value } }
    private var title: String { selectedIndex.map { options[$0].1 } ?? "" }

    var body: some View {
        Button(action: { open ? close() : show() }) {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: open)
                    .accessibilityHidden(true)
            }
            .font(AppStyle.Fonts.compact)
            .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(CaptureGlassOptionButtonStyle(selected: open, field: palette.field))
        .disabled(options.isEmpty)
        .accessibilityLabel(label).accessibilityValue(title)
        .accessibilityIdentifier("glass-choice-" + label)
        .onKeyPress(keys: [.downArrow, .upArrow, .return, .space]) { _ in
            guard !options.isEmpty else { return .ignored }
            show()
            return .handled
        }
        .background {
            if open {
                CaptureGlassPopover(title: label, options: choiceList, handleKey: keyDown, dismiss: close)
            }
        }
        .onChange(of: enabled) { _, enabled in if !enabled { close() } }
        .task(id: committing) {
            guard committing else { return }
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(180)) }
            if !Task.isCancelled { close() }
        }
    }

    private var choiceList: some View {
        VStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let item = options[index]
                Button { commit(index) } label: {
                    HStack(spacing: 6) {
                        Text(item.1).foregroundStyle(highlighted == index ? palette.accent : Color.primary)
                        Spacer(minLength: 4)
                        if value == item.0 {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.accent).accessibilityHidden(true)
                        }
                    }
                    .font(AppStyle.Fonts.compact)
                    .padding(.horizontal, 10).frame(width: listWidth, height: rowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassChoiceRowStyle { down in
                    if down { pressed = index }
                    else if pressed == index { pressed = nil }
                })
                .interactivePointer()
                .onToolbarHover { inside in
                    if inside && !committing { hovered = index }
                    else if hovered == index { hovered = nil }
                }
                .accessibilityLabel(item.1)
                .accessibilityIdentifier("glass-choice-" + label + "-" + item.1)
                .accessibilityAddTraits(value == item.0 ? .isSelected : [])
            }
        }
        .background {
            CaptureGlassOptionTrack(selection: highlighted, pressed: pressed, count: options.count, axis: .vertical,
                                    cellExtent: rowHeight, spacing: 2, lensSize: CGSize(width: listWidth, height: rowHeight - 2))
        }
        .padding(5)
    }

    private func show() {
        guard enabled, !options.isEmpty else { return }
        hovered = nil
        keyboardIndex = selectedIndex ?? 0
        pressed = nil
        committing = false
        open = true
    }

    private func close() {
        open = false
        keyboardIndex = nil; hovered = nil
        pressed = nil
        committing = false
    }

    private func commit(_ index: Int) {
        guard enabled, options.indices.contains(index) else { return }
        keyboardIndex = index; hovered = nil
        value = options[index].0
        committing = true
    }

    private func keyDown(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, !options.isEmpty else { return false }
        let current = highlighted ?? 0
        switch Int(event.keyCode) {
        case kVK_Escape, kVK_Tab: close()
        case kVK_DownArrow: keyboardIndex = min(options.count - 1, current + 1)
        case kVK_UpArrow: keyboardIndex = max(0, current - 1)
        case kVK_Home: keyboardIndex = 0
        case kVK_End: keyboardIndex = options.count - 1
        case kVK_Return, kVK_Space, kVK_ANSI_KeypadEnter: commit(current)
        default: return false
        }
        return true
    }
}

private struct GlassChoiceRowStyle: ButtonStyle {
    let pressed: (Bool) -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, down in pressed(down) }
    }
}

private struct ToolChoiceControl<Value: Hashable>: NSViewRepresentable {
    @Binding var value: Value
    let options: [(Value, String)]
    let label: String
    let enabled: Bool
    @Environment(\.captureToolbarControls) private var palette
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = ToolChoiceButton(frame: .zero, pullsDown: false)
        let cell = ToolChoiceCell(textCell: "", pullsDown: false)
        cell.arrowPosition = .noArrow
        button.cell = cell
        button.isBordered = false
        button.font = .systemFont(ofSize: AppStyle.Fonts.compactPointSize)
        button.target = context.coordinator; button.action = #selector(Coordinator.choose(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = enabled
        (button.cell as? ToolChoiceCell)?.palette = palette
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
    var palette = CaptureToolbarControlPalette.system

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        let shape = NSBezierPath(roundedRect: cellFrame.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: palette.fieldRadius, yRadius: palette.fieldRadius)
        NSColor(isHighlighted ? palette.accent.opacity(0.22) : palette.field).setFill()
        shape.fill()
        NSColor(palette.edge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: AppStyle.Fonts.compactPointSize),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.75)
        ]
        let text = title as NSString
        let height = text.size(withAttributes: attributes).height
        text.draw(in: CGRect(x: cellFrame.minX + 8, y: cellFrame.midY - height / 2,
                             width: max(0, cellFrame.width - 32), height: height), withAttributes: attributes)
        let ink = palette.skin == .system ? NSColor.labelColor : NSColor(palette.accent)
        InterfaceIcons.image(symbol: "chevron.down", size: 12, color: ink)
            .draw(in: CGRect(x: cellFrame.maxX - 20, y: cellFrame.midY - 6, width: 12, height: 12),
                  from: .zero, operation: .sourceOver, fraction: 0.75, respectFlipped: true, hints: nil)
    }
}
