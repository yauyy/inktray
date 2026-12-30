import SwiftUI
import AppKit

private typealias ViewState<Value> = SwiftUI.State<Value>

/// Compact settings choices share one moving selection surface.
struct SettingsTab<Value: Hashable> {
    let value: Value
    let title: String
}

struct SettingsTabs<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [SettingsTab<Value>]
    var compact = false
    @Environment(\.captureToolbarControls) private var controls
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled
    @Namespace private var compactAnimation
    @FocusState private var focusedValue: Value?

    private var compactFill: Color {
        switch controls.skin {
        case .system: Color(nsColor: .controlBackgroundColor)
        case .cat: Color(red: 0.95, green: 0.72, blue: 0.50)
        case .glass: CaptureGlassPalette.restingFill(dark: controls.dark, increasedContrast: controls.increasedContrast)
        }
    }

    private func ink(selected: Bool) -> Color {
        guard enabled else { return .secondary }
        guard compact else { return selected || contrast == .increased ? .primary : .secondary }
        guard selected else { return .primary }
        switch controls.skin {
        case .system: return .primary
        case .cat: return Color(red: 0.28, green: 0.18, blue: 0.11)
        case .glass: return controls.accent
        }
    }

    /// A group sizes to its widest selected label so choosing a new tab never moves the track.
    private var fittedSegmentWidth: CGFloat? {
        guard !compact else { return nil }
        let font = NSFont.systemFont(ofSize: AppStyle.Fonts.bodyPointSize, weight: .medium)
        let widest = options.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(52, ceil(widest) + 2 * AppStyle.Space.lg)
    }

    var body: some View {
        let segmentWidth = fittedSegmentWidth
        let radius: CGFloat = compact ? (controls.skin == .glass ? 14 : AppStyle.Radius.inner) : AppStyle.Radius.inner
        let height = AppStyle.Size.control - 4
        HStack(spacing: compact ? 2 : 0) {
            ForEach(Array(options.enumerated()), id: \.element.value) { index, option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font((compact ? AppStyle.Fonts.compact : AppStyle.Fonts.body).weight(selected ? .medium : .regular))
                        .foregroundStyle(ink(selected: selected))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .frame(width: segmentWidth, height: height)
                        .background {
                            if compact && selected {
                                RoundedRectangle(cornerRadius: radius)
                                    .fill(compactFill)
                                    .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: compactAnimation)
                            }
                        }
                        .contentShape(Rectangle())
                        .modifier(KeyboardFocusOutline(focused: focusedValue == option.value, radius: radius))
                }
                .buttonStyle(.plain)
                .interactivePointer()
                .focusable(interactions: .edit)
                .focused($focusedValue, equals: option.value)
                .focusEffectDisabled()
                .onKeyPress(keys: [.space, .return]) { _ in
                    guard enabled else { return .ignored }
                    selection = option.value
                    return .handled
                }
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
                    guard enabled else { return .ignored }
                    let forward = (key.key == .rightArrow) == (direction == .leftToRight)
                    let next = options[(index + (forward ? 1 : -1) + options.count) % options.count].value
                    selection = next
                    focusedValue = next
                    return .handled
                }
                .accessibilityLabel("\(title)，\(option.title)")
                .accessibilityIdentifier("settings-tab-\(title)-\(option.title)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background { if !compact { selectionSlide } }
        .padding(2)
        .background {
            if compact {
                RoundedRectangle(cornerRadius: radius + 2)
                    .fill(Color.primary.opacity(controls.skin == .glass ? 0.035 : 0.065))
            } else {
                let track = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
                track.fill(Color.primary.opacity(scheme == .dark ? 0.09 : 0.055))
                    .overlay {
                        if contrast == .increased { track.strokeBorder(AppStyle.Border.control(contrast), lineWidth: 1) }
                    }
            }
        }
        .animation(compact && !reduceMotion ? .easeInOut(duration: 0.18) : nil, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("settings-tabs-\(title)")
    }

    private var selectionSlide: some View {
        GeometryReader { geometry in
            if let index = options.firstIndex(where: { $0.value == selection }) {
                let width = geometry.size.width / CGFloat(options.count)
                let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.inner, style: .continuous)
                shape.fill(scheme == .dark ? Color(white: 0.30) : Color.white)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.58 : 0.08), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(scheme == .dark ? 0.22 : 0.08), radius: 1.5, y: 1)
                    .frame(width: width, height: geometry.size.height)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: (direction == .leftToRight ? 1 : -1) * CGFloat(index) * width)
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 0.78, 0.26, 1, duration: 0.24), value: index)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The disclosure button owns its pointer region, leaving inputs and drag rows alone.
struct SettingsDisclosure<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @ViewState private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: AppStyle.Space.sm) {
                    InterfaceIcon(symbol: "chevron.down", size: AppStyle.Size.iconSmall)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                        .foregroundStyle(.secondary)
                    Text(title).font(AppStyle.Fonts.body)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .appControlFocus(radius: AppStyle.Radius.control)
            .interactivePointer()
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                content().transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
    }
}

/// Keeping the palette in a popover anchors it to the color the user clicked.
struct AnchoredColorPicker: View {
    let title: String
    @Binding var hex: String
    @ViewState private var showingPalette = false

    var body: some View {
        Button { showingPalette.toggle() } label: {
            AppMenuLabel(value: hex.uppercased(), swatch: Color(nsColor: PinAppearance.color(hex)))
                .frame(width: 140)
        }
        .buttonStyle(.plain)
        .appControlFocus(radius: AppStyle.Radius.control)
        .interactivePointer()
        .help("选择\(title)")
        .accessibilityLabel(title)
        .accessibilityValue(hex)
        .popover(isPresented: $showingPalette, arrowEdge: .bottom) {
            SettingsColorPalette(title: title, hex: $hex).modifier(KeyboardFocusPresentation())
        }
    }
}

private struct SettingsColorPalette: View {
    let title: String
    @Binding var hex: String
    @ViewState private var draft = ""
    @ViewState private var invalidInput = false
    @Environment(\.dismiss) private var dismiss
    private let presets = ["#2F80E7", "#F75A56", "#F1A33C", "#EBCB45", "#57B979", "#8865DC", "#17191D", "#FFFFFF"]

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.md) {
            HStack {
                Text(title).font(AppStyle.Fonts.heading)
                Spacer()
                Button { dismiss() } label: {
                    InterfaceIcon(symbol: "xmark", size: AppStyle.Size.iconSmall)
                        .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                }.buttonStyle(.plain).appControlFocus(radius: AppStyle.Radius.small).interactivePointer().accessibilityLabel("关闭调色板")
            }
            HStack(spacing: AppStyle.Space.sm) {
                ForEach(presets, id: \.self) { preset in
                    Button { hex = preset; draft = preset; invalidInput = false } label: {
                        RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous)
                            .fill(Color(nsColor: PinAppearance.color(preset)))
                            .overlay(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
                            .overlay {
                                if hex.uppercased() == preset {
                                    InterfaceIcon(symbol: "checkmark", size: AppStyle.Size.iconSmall)
                                        .foregroundStyle(preset == "#EBCB45" || preset == "#FFFFFF" ? Color.black : Color.white)
                                }
                            }
                            .frame(width: 24, height: 24)
                            .contentShape(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous))
                    }.buttonStyle(.plain).appControlFocus(radius: AppStyle.Radius.small).interactivePointer().accessibilityLabel("选择颜色 \(preset)")
                }
            }
            Divider()
            channel("红", index: 0)
            channel("绿", index: 1)
            channel("蓝", index: 2)
            HStack(spacing: AppStyle.Space.sm) {
                RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous)
                    .fill(Color(nsColor: PinAppearance.color(hex)))
                    .overlay(RoundedRectangle(cornerRadius: AppStyle.Radius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    .frame(width: AppStyle.Size.control, height: AppStyle.Size.control)
                TextField("#RRGGBB", text: $draft)
                    .font(.system(size: AppStyle.Fonts.compactPointSize, design: .monospaced))
                    .appFormField()
                    .accessibilityLabel("十六进制颜色")
                    .onSubmit { applyDraft() }
                    .onChange(of: draft) {
                        invalidInput = false
                        if let valid = normalizedHex(draft), valid != hex { hex = valid }
                    }
                Button("完成") { if applyDraft() { dismiss() } }
                    .appActionButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
            }
            if invalidInput {
                Text("请输入 6 位十六进制颜色，例如 #2F80E7。")
                    .font(AppStyle.Fonts.caption).foregroundStyle(.red)
            }
        }
        .padding(AppStyle.Space.lg)
        .frame(width: 280)
        .onAppear { draft = hex.uppercased() }
        .onChange(of: hex) { draft = hex.uppercased() }
    }

    private func channel(_ label: String, index: Int) -> some View {
        HStack(spacing: AppStyle.Space.sm) {
            Text(label).font(AppStyle.Fonts.caption).frame(width: 16, alignment: .leading)
            Slider(value: Binding(get: { components[index] }, set: { value in
                var channels = components
                channels[index] = value
                hex = String(format: "#%02X%02X%02X", Int(channels[0].rounded()), Int(channels[1].rounded()), Int(channels[2].rounded()))
            }), in: 0...255, step: 1)
            .controlSize(.small)
            .interactivePointer()
            .accessibilityLabel("\(label)色通道")
            Text("\(Int(components[index].rounded()))")
                .font(.system(size: AppStyle.Fonts.captionPointSize, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
    }
    private var components: [Double] {
        let color = PinAppearance.color(hex).usingColorSpace(.sRGB) ?? .systemBlue
        return [Double(color.redComponent) * 255, Double(color.greenComponent) * 255, Double(color.blueComponent) * 255]
    }
    private func normalizedHex(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, UInt32(value, radix: 16) != nil else { return nil }
        return "#" + value.uppercased()
    }
    @discardableResult private func applyDraft() -> Bool {
        guard let value = normalizedHex(draft) else { invalidInput = true; return false }
        hex = value; draft = value; invalidInput = false
        return true
    }
}
