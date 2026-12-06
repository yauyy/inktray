import SwiftUI

private typealias FormState<Value> = SwiftUI.State<Value>

private struct AppControlPlate: View {
    var prominent = false
    var highlighted = false
    var pressed = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
        if prominent && enabled {
            shape.fill(AppStyle.accent)
                .overlay { shape.fill(.black.opacity(pressed ? 0.24 : highlighted ? 0.17 : 0.11)) }
        } else {
            let fill = enabled && pressed ? 0.12 : enabled && highlighted ? 0.08 : 0.045
            shape.fill(Color.primary.opacity(fill))
                .overlay { shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.4 : 0.10), lineWidth: 1) }
        }
    }
}

struct AppMenuLabel: View {
    let value: String
    var swatch: Color?
    @Environment(\.isEnabled) private var enabled
    @FormState private var hovering = false

    var body: some View {
        HStack(spacing: AppStyle.Space.sm) {
            if let swatch {
                Circle().fill(swatch)
                    .overlay { Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1) }
                    .frame(width: 15, height: 15).accessibilityHidden(true)
            }
            Text(verbatim: value).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            InterfaceIcon(symbol: "chevron.down", size: 12)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .font(AppStyle.Fonts.body)
        .foregroundStyle(enabled ? Color.primary : .secondary)
        .padding(.horizontal, AppStyle.Space.md)
        .frame(maxWidth: .infinity, minHeight: AppStyle.Size.control)
        .background { AppControlPlate(highlighted: hovering) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct AppChoiceMenu<Items: View>: View {
    let title: String
    let value: String
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) { AppMenuLabel(value: value) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .interactivePointer()
            .appControlFocus(radius: AppStyle.Radius.control)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .help(value)
    }
}

private struct AppActionButtonStyle: ButtonStyle {
    var prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @FormState private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppStyle.Fonts.button)
            .foregroundStyle(enabled ? (prominent ? Color.white : configuration.role == .destructive ? .red : .primary) : .secondary)
            .lineLimit(1)
            .padding(.horizontal, AppStyle.Space.md)
            .frame(minHeight: AppStyle.Size.control)
            .background { AppControlPlate(prominent: prominent, highlighted: hovering, pressed: configuration.isPressed) }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

extension View {
    func appActionButton(prominent: Bool = false) -> some View {
        buttonStyle(AppActionButtonStyle(prominent: prominent))
            .interactivePointer()
            .appControlFocus(radius: AppStyle.Radius.control)
    }

    func appFormField(multiline: Bool = false, focus: FocusState<Bool>.Binding? = nil) -> some View {
        textFieldStyle(.plain)
            .font(AppStyle.Fonts.body)
            .padding(.horizontal, AppStyle.Space.md)
            .padding(.vertical, multiline ? AppStyle.Space.sm : 0)
            .frame(maxWidth: .infinity, minHeight: AppStyle.Size.control, alignment: .leading)
            .background { AppControlPlate() }
            .appControlFocus(radius: AppStyle.Radius.control, focus: focus)
    }
}
