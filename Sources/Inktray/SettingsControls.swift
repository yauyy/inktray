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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Namespace private var selectionAnimation

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: selection == option.value ? .medium : .regular))
                        .foregroundStyle(enabled ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if selection == option.value {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                                    .matchedGeometryEffect(id: "selection", in: selectionAnimation)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .interactivePointer()
                .accessibilityLabel("\(title)，\(option.title)")
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 8))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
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
                HStack(spacing: 8) {
                    InterfaceIcon(symbol: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                        .foregroundStyle(.secondary)
                    Text(title).font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 42)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
            RoundedRectangle(cornerRadius: 5)
                .fill(Color(nsColor: PinAppearance.color(hex)))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .frame(width: 38, height: 24)
                .padding(3)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .interactivePointer()
        .help("选择\(title)")
        .accessibilityLabel(title)
        .accessibilityValue(hex)
        .popover(isPresented: $showingPalette, arrowEdge: .bottom) {
            SettingsColorPalette(title: title, hex: $hex)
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
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { dismiss() } label: {
                    InterfaceIcon(symbol: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22)
                }.buttonStyle(.plain).interactivePointer().accessibilityLabel("关闭调色板")
            }
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { preset in
                    Button { hex = preset; draft = preset; invalidInput = false } label: {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(nsColor: PinAppearance.color(preset)))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.16), lineWidth: 1))
                            .overlay {
                                if hex.uppercased() == preset {
                                    InterfaceIcon(symbol: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(preset == "#EBCB45" || preset == "#FFFFFF" ? Color.black : Color.white)
                                }
                            }
                            .frame(width: 24, height: 24)
                            .contentShape(RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).interactivePointer().accessibilityLabel("选择颜色 \(preset)")
                }
            }
            Divider()
            channel("红", index: 0)
            channel("绿", index: 1)
            channel("蓝", index: 2)
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: PinAppearance.color(hex)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    .frame(width: 34, height: 26)
                TextField("#RRGGBB", text: $draft)
                    .font(.system(size: 12, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("十六进制颜色")
                    .onSubmit { applyDraft() }
                    .onChange(of: draft) {
                        invalidInput = false
                        if let valid = normalizedHex(draft), valid != hex { hex = valid }
                    }
                Button("完成") { if applyDraft() { dismiss() } }
                    .interactivePointer()
                    .keyboardShortcut(.defaultAction)
            }
            if invalidInput {
                Text("请输入 6 位十六进制颜色，例如 #2F80E7。")
                    .font(.system(size: 10)).foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 280)
        .onAppear { draft = hex.uppercased() }
        .onChange(of: hex) { draft = hex.uppercased() }
    }

    private func channel(_ label: String, index: Int) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 11)).frame(width: 12)
            Slider(value: Binding(get: { components[index] }, set: { value in
                var channels = components
                channels[index] = value
                hex = String(format: "#%02X%02X%02X", Int(channels[0].rounded()), Int(channels[1].rounded()), Int(channels[2].rounded()))
            }), in: 0...255, step: 1)
            .controlSize(.small)
            .interactivePointer()
            .accessibilityLabel("\(label)色通道")
            Text("\(Int(components[index].rounded()))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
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
