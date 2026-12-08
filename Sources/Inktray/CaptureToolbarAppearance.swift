import AppKit
import SwiftUI

struct CaptureToolbarRun: Identifiable {
    var items: [CaptureMainToolbarItem]
    var id: String { items.first?.rawValue ?? "actions" }
    var isDrawing: Bool { items.first?.isSkinDrawingTool == true }

    static func grouped(_ items: [CaptureMainToolbarItem]) -> [Self] {
        var runs: [Self] = []
        for item in items {
            if runs.last?.isDrawing == item.isSkinDrawingTool {
                runs[runs.count - 1].items.append(item)
            } else {
                runs.append(Self(items: [item]))
            }
        }
        return runs.isEmpty ? [Self(items: [])] : runs
    }
}

extension CaptureMainToolbarItem {
    var isSkinDrawingTool: Bool { markTool != nil || self == .colorPicker }
}

enum CaptureGlassPalette {
    static func plateFill(dark: Bool, accessible: Bool) -> Color {
        if accessible { return Color(white: dark ? 0.18 : 0.94) }
        let tint = dark ? Color(red: 0.18, green: 0.19, blue: 0.21)
                        : Color(red: 0.96, green: 0.97, blue: 0.98)
        return tint.opacity(0.72)
    }

    static func selectedInk(dark: Bool, increasedContrast: Bool) -> Color {
        if dark { return Color(red: 0.34, green: 0.69, blue: 1) }
        return increasedContrast ? Color(red: 0, green: 0.25, blue: 0.64) : Color(.sRGB, red: 0, green: 0.50, blue: 0.98)
    }

    static func restingFill(dark: Bool, increasedContrast: Bool) -> Color {
        if dark { return Color.white.opacity(increasedContrast ? 0.24 : 0.15) }
        return Color(red: 0.10, green: 0.15, blue: 0.19).opacity(increasedContrast ? 0.21 : 0.13)
    }
}

@MainActor enum CaptureToolbarArt {
    static let perched = SkinResources.url("perched-cat", extension: "svg").flatMap(NSImage.init(contentsOf:))
    static let coast = SkinResources.url("coast-preview", extension: "jpg").flatMap(NSImage.init(contentsOf:))
    // The adjacent SF symbols extend outside their nominal 18 pt layout frame.
    static let scrollCapture = InterfaceIcons.image(symbol: "scroll-capture", size: 20)
    private static let source: [String: String] = {
        guard let url = SkinResources.url("CatToolbarIcons", extension: "json"),
              let data = try? Data(contentsOf: url),
              let icons = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return icons
    }()
    private static var images: [String: NSImage] = [:]
    private static let alias = [
        "cursorarrow":"select", "circle":"ellipse", "pencil":"pen", "arrow.up.right":"arrow",
        "textformat":"text", "1.circle":"number", "paintbrush.pointed.fill":"mosaic",
        "arrow.uturn.backward":"undo", "arrow.uturn.forward":"redo", "square.and.arrow.down":"save",
        "xmark":"close", "document.on.document":"copy", "app":"radius", "text.viewfinder":"ocr",
        "character.bubble":"translate", "arrow.triangle.2.circlepath":"refresh", "chevron.down":"chevron", "ellipsis":"more"
    ]
    static func cat(_ symbol: String, dark: Bool) -> NSImage? {
        let key = alias[symbol] ?? symbol
        let cacheKey = key + (dark ? "-light" : "-dark")
        if let image = images[cacheKey] { return image }
        guard let svg = source[key] else { return nil }
        let art = svg.replacingOccurrences(of: "var(--skin-icon-accent,currentColor)", with: dark ? "#E3A575" : "#A85E31")
            .replacingOccurrences(of: "currentColor", with: dark ? "#F3DDC4" : "#533727")
        let image = NSImage(data: Data(art.utf8))
        images[cacheKey] = image
        return image
    }
}

struct CaptureSkinGlyph: View {
    let symbol: String
    var size: CGFloat = AppStyle.Size.icon
    var selected = false
    @Environment(\.captureToolbarSkin) private var skin
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if skin == .cat, let image = CaptureToolbarArt.cat(symbol, dark: scheme == .dark && !selected) {
            Image(nsImage: image).resizable().frame(width: size, height: size).accessibilityHidden(true)
        } else if skin == .glass && symbol == "scroll" {
            Image(nsImage: CaptureToolbarArt.scrollCapture)
                .renderingMode(.template).resizable()
                .frame(width: size * 20 / 18, height: size * 20 / 18)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else if skin == .glass && !["grip", "auto-scroll", "axis-move"].contains(symbol) {
            Group {
                if symbol == "textformat" { Text(verbatim: "T").font(.system(size: size + 1, weight: .semibold, design: .serif)) }
                else { Image(systemName: symbol == "paintbrush.pointed.fill" ? "checkerboard.rectangle" : symbol)
                    .symbolRenderingMode(.monochrome).font(.system(size: size - 1, weight: .medium)) }
            }.frame(width: size, height: size).accessibilityHidden(true)
        } else {
            InterfaceIcon(symbol: symbol, size: size)
        }
    }
}

struct CaptureChromeButton: View {
    let symbol: String, title: String
    var selected = false
    var hovered: Bool? = nil
    var targetSize: CGFloat = AppStyle.Size.iconButton
    var targetWidth: CGFloat?
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            CaptureSkinGlyph(symbol: symbol, selected: selected).frame(width: targetWidth ?? targetSize, height: targetSize).contentShape(Rectangle())
        }
        .captureToolbarButton(selected: selected, hovered: hovered)
        .help(title).accessibilityLabel(title)
    }
}

extension View {
    func captureToolbarButton(selected: Bool = false, hovered: Bool? = nil) -> some View {
        modifier(CaptureToolbarButtonAppearance(selected: selected, hovered: hovered))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private typealias SkinButtonState<Value> = SwiftUI.State<Value>
private struct CaptureToolbarButtonAppearance: ViewModifier {
    let selected: Bool
    let hovered: Bool?
    @Environment(\.captureToolbarSkin) private var skin
    @Environment(\.captureToolbarControls) private var controls
    @SkinButtonState private var inside = false

    func body(content: Content) -> some View {
        if skin == .system {
            content.buttonStyle(IconButtonStyle(selected: selected, hovered: hovered))
        } else if skin == .glass, let shape = controls.glassButtonShape {
            content.buttonStyle(CaptureGlassOptionButtonStyle(selected: selected, externalHover: hovered, shape: shape))
                .interactivePointer()
        } else {
            content.buttonStyle(CaptureStyledButton(skin: skin, selected: selected, hovered: hovered ?? inside))
                .onHover { if hovered == nil { inside = $0 } }
                .interactivePointer()
        }
    }
}

private struct CaptureStyledButton: ButtonStyle {
    let skin: CaptureSkin
    let selected: Bool
    let hovered: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let cat = skin == .cat
        let dark = scheme == .dark, increased = contrast == .increased
        let shape = RoundedRectangle(cornerRadius: cat ? AppStyle.Radius.control : 14, style: .continuous)
        configuration.label.foregroundStyle(selected && !cat ? CaptureGlassPalette.selectedInk(dark: dark, increasedContrast: increased) : Color.primary)
            .background {
                if selected && cat {
                    shape.fill(LinearGradient(colors: [Color(red: 0.98, green: 0.79, blue: 0.58),
                                                      Color(red: 0.91, green: 0.66, blue: 0.42)], startPoint: .top, endPoint: .bottom))
                        .overlay { shape.strokeBorder(Color.brown.opacity(0.45), lineWidth: 0.75) }
                } else if selected {
                    Capsule().fill(CaptureGlassPalette.restingFill(dark: dark, increasedContrast: increased)).frame(height: 22)
                } else if configuration.isPressed || hovered {
                    shape.fill(Color.primary.opacity(configuration.isPressed ? 0.17 : 0.075))
                }
            }
            .opacity(enabled ? 1 : 0.35)
    }
}

struct CaptureSkinRoot: ViewModifier {
    var toolbar: CaptureSkin?
    @Environment(\.captureToolbarSkin) private var inheritedToolbar
    func body(content: Content) -> some View {
        content.environment(\.captureToolbarSkin, toolbar ?? inheritedToolbar)
    }
}
