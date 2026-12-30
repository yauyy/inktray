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
                .overlay { shape.fill(.black.opacity(pressed ? 0.22 : highlighted ? 0.12 : 0.04)) }
        } else {
            shape.fill(AppStyle.Surface.control(highlighted: highlighted, pressed: pressed, enabled: enabled))
                .overlay { shape.strokeBorder(AppStyle.Border.control(contrast), lineWidth: 1) }
        }
    }
}

enum AppPanelRole {
    case card
    case editable
    case recessed
}

/// Shared surface container across Settings, Translation, and History panels.
struct AppPanelSurface: ViewModifier {
    let role: AppPanelRole
    var focused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.panel, style: .continuous)
        let fill: Color = switch role {
        case .card: AppStyle.Surface.card
        case .editable: AppStyle.Surface.input
        case .recessed: AppStyle.Surface.recessed(scheme)
        }
        let strokeColor: Color = focused
            ? AppStyle.Border.focused
            : (role == .editable ? AppStyle.Border.control(contrast) : AppStyle.Border.subtle(contrast))
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: focused ? 1.5 : 1)
                    .allowsHitTesting(false)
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
                    .frame(width: AppStyle.Size.iconMedium, height: AppStyle.Size.iconMedium)
                    .accessibilityHidden(true)
            }
            Text(verbatim: value).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            InterfaceIcon(symbol: "chevron.down", size: AppStyle.Size.iconSmall)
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

struct AppSearchField: View {
    let placeholder: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: AppStyle.Space.sm) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(AppStyle.Fonts.body)
                .focused(focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused.wrappedValue = true
                } label: {
                    InterfaceIcon(symbol: "close", size: AppStyle.Size.iconSmall)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .interactivePointer()
                .help("清除搜索")
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, AppStyle.Space.md)
        .frame(height: AppStyle.Size.control)
        .background {
            let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
            shape.fill(focused.wrappedValue ? AppStyle.Surface.input : AppStyle.Surface.control())
                .overlay {
                    shape.strokeBorder(
                        focused.wrappedValue ? AppStyle.Border.focused : AppStyle.Border.control(contrast),
                        lineWidth: focused.wrappedValue ? 1.5 : 1
                    )
                }
        }
    }
}

struct AppToolbarActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppStyle.Space.xs) {
                InterfaceIcon(symbol: symbol, size: AppStyle.Size.iconMedium)
                Text(verbatim: title).font(AppStyle.Fonts.body).lineLimit(1)
            }
            .padding(.horizontal, AppStyle.Space.sm)
            .frame(height: AppStyle.Size.control)
            .contentShape(Rectangle())
        }
        .buttonStyle(IconButtonStyle())
        .appControlFocus(radius: AppStyle.Radius.control)
    }
}

struct AppPrimaryCapsuleButton: View {
    let title: String
    var shortcutHint: String? = nil
    let action: () -> Void
    @FormState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: AppStyle.Space.sm) {
                Text(verbatim: title).font(AppStyle.Fonts.button)
                if let shortcutHint {
                    Text(verbatim: shortcutHint)
                        .font(AppStyle.Fonts.caption)
                        .opacity(0.8)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(AppPrimaryCapsuleButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .interactivePointer()
        .appControlFocus(radius: AppStyle.Radius.pill)
    }
}

private struct AppPrimaryCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .padding(.horizontal, AppStyle.Space.lg)
            .frame(height: AppStyle.Size.control)
            .background {
                if enabled {
                    Capsule().fill(AppStyle.accent)
                        .overlay { Capsule().fill(.black.opacity(configuration.isPressed ? 0.22 : hovering ? 0.12 : 0.04)) }
                } else {
                    Capsule().fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(Capsule())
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

    func appPanelSurface(_ role: AppPanelRole, focused: Bool = false) -> some View {
        modifier(AppPanelSurface(role: role, focused: focused))
    }
}
