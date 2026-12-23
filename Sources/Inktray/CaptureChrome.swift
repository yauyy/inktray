import AppKit
import SwiftUI

/// All coordinates are local to the flipped capture view, never screen pixels.
enum CaptureChromeLayout {
    static let gap: CGFloat = 6
    static let buttonSpacing: CGFloat = 2
    static let disclosureWidth: CGFloat = 10
    static let rowHeight = AppStyle.Size.iconButton + 2 * AppStyle.Space.sm
    static func gripWidth(_ skin: CaptureSkin) -> CGFloat { skin == .cat ? 34 : 16 }
    static let selectionGap: CGFloat = 10
    static let margin: CGFloat = 8
    static let glassExpansionInset: CGFloat = 4.5
    static let glassTrackHeight: CGFloat = 40
    static let glassVerticalInset: CGFloat = 4
    static let glassSideInset = CGSize(width: 1, height: 4)
    static let toolbarSize = toolbarSize(configuration: CaptureToolbarConfiguration())
    static let optionsSize = CGSize(width: 660, height: 44)
    static let sideSize = sideSize(configuration: CaptureToolbarConfiguration())
    static let radiusSize = CGSize(width: 190, height: 44)
    static let sideButtonSize = AppStyle.Size.iconButton
    static let sideButtonCount = 4

    static func toolbarSize(configuration: CaptureToolbarConfiguration, skin: CaptureSkin = .system) -> CGSize {
        let items = configuration.visibleMainItems
        let width: CGFloat
        if skin == .glass {
            width = glassWidth(items: items, cell: 50) + 2 * glassExpansionInset
        } else {
            let buttons = CGFloat(items.count + 1) // includes More
            width = gripWidth(skin) + buttons * (AppStyle.Size.iconButton + buttonSpacing)
                + (items.contains(.shape) ? disclosureWidth : 0) + 2 * AppStyle.Space.sm
        }
        return CGSize(width: width, height: rowHeight)
    }

    static func glassWidth(items: [CaptureMainToolbarItem], cell: CGFloat) -> CGFloat {
        let groups = CaptureToolbarRun.grouped(items).count
        let cells = items.reduce(CGFloat.zero) { total, item in
            total + (item.isSkinDrawingTool ? cell : AppStyle.Size.iconButton) + (item == .shape ? disclosureWidth : 0)
        }
        // The groups share one background and one pair of outer insets.
        let fixed = gripWidth(.glass) + AppStyle.Size.iconButton + 2 * AppStyle.Space.sm
        return fixed + cells + CGFloat(items.count + 1) * buttonSpacing + CGFloat(groups - 1) * (gap - buttonSpacing)
    }

    static func sideSize(configuration: CaptureToolbarConfiguration) -> CGSize {
        let count = configuration.visibleSideItems.count
        guard count > 0 else { return .zero }
        return CGSize(width: 42, height: CGFloat(count) * sideButtonSize + CGFloat(count - 1) * gap + 20)
    }

    static func radiusButtonCenterY(side: CGRect, radiusIndex: Int = 0, itemCount: Int = sideButtonCount) -> CGFloat {
        let count = max(1, itemCount)
        let contentHeight = CGFloat(count) * sideButtonSize + CGFloat(count - 1) * gap
        return side.minY + (side.height - contentHeight) / 2 + sideButtonSize / 2 + CGFloat(radiusIndex) * (sideButtonSize + gap)
    }

    static func radius(side: CGRect, bounds: CGRect, radiusIndex: Int = 0, itemCount: Int = sideButtonCount) -> CGRect {
        let right = side.maxX + gap
        let x = right + radiusSize.width <= bounds.maxX - margin ? right : side.minX - gap - radiusSize.width
        return clamped(CGRect(x: x, y: radiusButtonCenterY(side: side, radiusIndex: radiusIndex, itemCount: itemCount) - radiusSize.height / 2,
                              width: radiusSize.width, height: radiusSize.height), in: bounds)
    }

    static func clamped(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let size = CGSize(width: min(rect.width, area.width), height: min(rect.height, area.height))
        return CGRect(x: min(max(area.minX, rect.minX), area.maxX - size.width),
                      y: min(max(area.minY, rect.minY), area.maxY - size.height), width: size.width, height: size.height)
    }

    static func toolbar(selection: CGRect, bounds: CGRect, manualOrigin: CGPoint?, configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration(),
                        skin: CaptureSkin = .system) -> CGRect {
        let size = toolbarSize(configuration: configuration, skin: skin)
        if let manualOrigin { return clamped(CGRect(origin: manualOrigin, size: size), in: bounds) }
        let inset = skin == .glass ? glassVerticalInset : 0
        let below = selection.maxY + selectionGap - inset
        let above = selection.minY - selectionGap - size.height + inset
        let y: CGFloat
        if below + size.height <= bounds.maxY - margin { y = below }
        else if above >= bounds.minY + margin { y = above }
        else { y = selection.maxY - selectionGap - size.height + inset }
        let right = selection.maxX + (skin == .glass ? glassExpansionInset : 0)
        return clamped(CGRect(x: right - size.width, y: y, width: size.width, height: size.height), in: bounds)
    }

    private static func visibleToolbar(_ host: CGRect, skin: CaptureSkin) -> CGRect {
        skin == .glass ? host.insetBy(dx: 0, dy: glassVerticalInset) : host
    }

    static func options(toolbar host: CGRect, selection: CGRect, bounds: CGRect, skin: CaptureSkin = .system) -> CGRect {
        let toolbar = visibleToolbar(host, skin: skin)
        let preferAbove = toolbar.maxY <= selection.minY
        let below = toolbar.maxY + gap
        let above = toolbar.minY - gap - optionsSize.height
        let y = preferAbove && above >= bounds.minY + margin ? above :
            (below + optionsSize.height <= bounds.maxY - margin ? below : above)
        let x = skin == .glass ? toolbar.midX - optionsSize.width / 2 : toolbar.maxX - optionsSize.width
        return clamped(CGRect(origin: CGPoint(x: x, y: y), size: optionsSize), in: bounds)
    }

    /// The side column belongs to the selection, not to the main/options rows.
    /// In particular, a short selection must never push it below those rows.
    static func side(selection: CGRect, bounds: CGRect, avoiding _: [CGRect] = [],
                     configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration(), skin: CaptureSkin = .system) -> CGRect {
        let sideSize = sideSize(configuration: configuration)
        guard sideSize != .zero else { return .zero }
        let inset = skin == .glass ? glassSideInset : .zero
        let right = selection.maxX + gap
        let left = selection.minX - gap - sideSize.width
        let x = right + sideSize.width + inset.width <= bounds.maxX - margin ? right :
            (left - inset.width >= bounds.minX + margin ? left : selection.maxX - gap - sideSize.width)
        let resting = CGRect(x: x, y: selection.minY, width: sideSize.width, height: sideSize.height)
        return clamped(resting.insetBy(dx: -inset.width, dy: -inset.height), in: bounds)
    }

    static func visibleSideToolbar(_ host: CGRect, skin: CaptureSkin) -> CGRect {
        skin == .glass ? host.insetBy(dx: glassSideInset.width, dy: glassSideInset.height) : host
    }

    struct Frames {
        let toolbar: CGRect
        let options: CGRect
        let side: CGRect
        let radius: CGRect

        func optionsHost(size: CGSize, skin: CaptureSkin) -> CGRect {
            if skin == .glass {
                // Use the edge facing the main plate. Only the measured controls intercept clicks.
                let x = min(max(toolbar.midX - size.width / 2, options.minX), options.maxX - size.width)
                let y = options.midY > toolbar.midY ? options.minY : options.maxY - size.height
                return CGRect(origin: CGPoint(x: x, y: y), size: size)
            }
            return CGRect(x: options.midX - size.width / 2, y: options.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
    }

    /// Reserve both transient panels even when hidden. Choosing another tool or
    /// opening the radius slider cannot move a control under the pointer.
    static func arrange(selection: CGRect, bounds: CGRect, manualOrigin: CGPoint?, showsSide: Bool = true,
                        showsMain: Bool = true, configuration: CaptureToolbarConfiguration = CaptureToolbarConfiguration(),
                        skin: CaptureSkin = .system) -> Frames {
        let area = bounds.insetBy(dx: margin, dy: margin)
        let sideItems = configuration.visibleSideItems
        let anchoredSide = showsSide && !sideItems.isEmpty ? side(selection: selection, bounds: bounds, configuration: configuration, skin: skin) : .zero
        let radiusIndex = sideItems.firstIndex(of: .radius)
        let anchoredRadius = !anchoredSide.isEmpty && radiusIndex != nil ?
            radius(side: visibleSideToolbar(anchoredSide, skin: skin), bounds: bounds,
                   radiusIndex: radiusIndex!, itemCount: sideItems.count) : .zero
        guard showsMain else { return Frames(toolbar: .zero, options: .zero, side: anchoredSide, radius: anchoredRadius) }
        // A hidden side column reserves no space for itself or its radius panel.
        let obstacles = [anchoredSide, anchoredRadius].filter { !$0.isEmpty }
        let preferred = toolbar(selection: selection, bounds: bounds, manualOrigin: manualOrigin, configuration: configuration, skin: skin)
        let width = preferred.width, height = preferred.height
        let optionWidth = min(optionsSize.width, area.width)
        let optionHeight = min(optionsSize.height, area.height)
        let xs = [preferred.minX, area.minX, area.maxX - width] +
            obstacles.flatMap { [$0.minX - gap - width, $0.maxX + gap] }
        let inset = skin == .glass ? glassVerticalInset : 0
        let ys = [preferred.minY, selection.maxY + selectionGap - inset,
                  selection.minY - selectionGap - height + inset, area.minY, area.maxY - height] +
            obstacles.flatMap { [$0.maxY + gap - inset, $0.minY - gap - height + inset] }
        var best: Frames?
        var bestMainDistance = CGFloat.greatestFiniteMagnitude
        var bestOptionDistance = CGFloat.greatestFiniteMagnitude
        for x in xs { for y in ys {
            let main = clamped(CGRect(x: x, y: y, width: width, height: height), in: bounds)
            let plate = visibleToolbar(main, skin: skin)
            guard obstacles.allSatisfy({ separated(plate, $0) }) else { continue }
            let preferredOptions = options(toolbar: main, selection: selection, bounds: bounds, skin: skin)
            let optionXs = [preferredOptions.minX, main.minX, area.minX, area.maxX - optionWidth] +
                obstacles.flatMap { [$0.minX - gap - optionWidth, $0.maxX + gap] }
            let optionYs = [preferredOptions.minY, plate.maxY + gap, plate.minY - gap - optionHeight]
            for optionX in optionXs { for optionY in optionYs {
                // Only clamp horizontally: vertical clamping could cover the
                // main row at the bottom of a display.
                let ox = min(max(area.minX, optionX), area.maxX - optionWidth)
                let option = CGRect(x: ox, y: optionY, width: optionWidth, height: optionHeight)
                guard area.contains(option), separated(option, plate),
                      obstacles.allSatisfy({ separated(option, $0) }) else { continue }
                let mainDistance = hypot(main.minX - preferred.minX, main.minY - preferred.minY)
                let optionDistance = hypot(option.minX - preferredOptions.minX, option.minY - preferredOptions.minY)
                if mainDistance < bestMainDistance - 0.01 ||
                    (abs(mainDistance - bestMainDistance) <= 0.01 && optionDistance < bestOptionDistance) {
                    best = Frames(toolbar: main, options: option, side: anchoredSide, radius: anchoredRadius)
                    bestMainDistance = mainDistance; bestOptionDistance = optionDistance
                }
            } }
        } }
        // macOS desktop sizes have room for this arrangement. Keep all controls
        // clamped for an unusually short virtual display that cannot fit them.
        return best ?? Frames(toolbar: preferred,
                              options: options(toolbar: preferred, selection: selection, bounds: bounds, skin: skin),
                              side: anchoredSide, radius: anchoredRadius)
    }

    private static func separated(_ first: CGRect, _ second: CGRect) -> Bool {
        first.maxX + gap <= second.minX || second.maxX + gap <= first.minX ||
        first.maxY + gap <= second.minY || second.maxY + gap <= first.minY
    }

}

/// Theme inside an actual toolbar. Settings sliders elsewhere keep their usual AppKit styling.
struct CaptureToolbarControlPalette {
    let skin: CaptureSkin
    let dark: Bool
    let increasedContrast: Bool
    var isOptionBar = false
    static let system = Self(skin: .system, dark: false, increasedContrast: false)

    var accent: Color {
        switch skin {
        case .system: AppStyle.accent
        case .glass: CaptureGlassPalette.selectedInk(dark: dark, increasedContrast: increasedContrast)
        case .cat: dark ? Color(red: 0.96, green: 0.76, blue: 0.51) : Color(red: 0.53, green: 0.31, blue: 0.16)
        }
    }

    var field: Color {
        switch skin {
        case .system: Color.primary.opacity(0.06)
        case .glass: Color.white.opacity(dark ? 0.12 : 0.32)
        case .cat: dark ? Color(red: 0.23, green: 0.17, blue: 0.13) : Color(red: 1, green: 0.97, blue: 0.90)
        }
    }

    var edge: Color {
        switch skin {
        case .system: Color.primary.opacity(0.10)
        case .glass: Color.primary.opacity(increasedContrast ? 0.46 : 0.24)
        case .cat: accent.opacity(increasedContrast ? 0.64 : 0.40)
        }
    }

    var fieldRadius: CGFloat { skin == .glass ? 11 : AppStyle.Radius.control }
}

private enum CaptureToolbarControlKey: EnvironmentKey {
    static let defaultValue = CaptureToolbarControlPalette.system
}

private enum CaptureFloatingGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var captureToolbarControls: CaptureToolbarControlPalette {
        get { self[CaptureToolbarControlKey.self] }
        set { self[CaptureToolbarControlKey.self] = newValue }
    }

    fileprivate var captureFloatingGlass: Bool {
        get { self[CaptureFloatingGlassKey.self] }
        set { self[CaptureFloatingGlassKey.self] = newValue }
    }
}

struct CaptureToolbarSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.captureToolbarSkin) private var skin
    var cornerRadius: CGFloat = AppStyle.Radius.panel
    var glassTrackHeight: CGFloat?
    /// Taller popovers use a rounded panel; a single row or side column stays a capsule.
    var glassCornerRadius: CGFloat?
    var isOptionBar = false

    func body(content: Content) -> some View {
        surface(content)
            .environment(\.captureToolbarControls, CaptureToolbarControlPalette(
                skin: skin, dark: colorScheme == .dark, increasedContrast: contrast == .increased, isOptionBar: isOptionBar))
    }

    @ViewBuilder private func surface(_ content: Content) -> some View {
        let dark = colorScheme == .dark
        switch skin {
        case .system:
            let background = dark ? Color(red: 0.18, green: 0.18, blue: 0.19) : Color(red: 0.93, green: 0.93, blue: 0.94)
            let border = dark ? Color(red: 0.28, green: 0.28, blue: 0.29) : Color(red: 0.85, green: 0.85, blue: 0.86)
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            content.background(background, in: shape)
                .overlay { shape.strokeBorder(border, lineWidth: 1).allowsHitTesting(false) }
                .tint(AppStyle.accent)
        case .glass:
            content.background {
                Group {
                    if let glassCornerRadius {
                        CaptureGlassPlate(shape: RoundedRectangle(cornerRadius: glassCornerRadius, style: .continuous))
                    } else {
                        CaptureGlassPlate(shape: Capsule())
                    }
                }.frame(height: glassTrackHeight).allowsHitTesting(false)
            }
            .tint(AppStyle.accent)
        case .cat:
            let shape = RoundedRectangle(cornerRadius: min(15, cornerRadius + 4), style: .continuous)
            let colors = dark ? [Color(red: 0.32, green: 0.25, blue: 0.20), Color(red: 0.19, green: 0.14, blue: 0.11)]
                              : [Color(red: 1, green: 0.98, blue: 0.92), Color(red: 0.97, green: 0.91, blue: 0.80), Color(red: 0.93, green: 0.83, blue: 0.69)]
            content.background(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom), in: shape)
                .overlay { shape.strokeBorder(Color.brown.opacity(0.49), lineWidth: 0.85).allowsHitTesting(false) }
                .tint(dark ? Color(red: 0.96, green: 0.76, blue: 0.51) : Color(red: 0.53, green: 0.31, blue: 0.16))
        }
    }
}

/// Separate panel windows need to contain the edges the capture overlay normally draws into the surrounding canvas.
struct CaptureFloatingToolbarInsets: ViewModifier {
    var floating = true
    @Environment(\.captureToolbarSkin) private var skin

    func body(content: Content) -> some View {
        let glass = floating && skin == .glass
        content
            .background {
                if glass { FloatingGlassBacking().allowsHitTesting(false).accessibilityHidden(true) }
            }
            .padding(.horizontal, glass ? CaptureChromeLayout.glassExpansionInset : 0)
            .padding(.vertical, glass ? CaptureChromeLayout.glassVerticalInset : 0)
            .environment(\.captureFloatingGlass, glass)
    }
}

/// WindowServer can pass clicks through SwiftUI's glass layers. Back each
/// visible row separately so its animation insets and the gap stay transparent.
private struct FloatingGlassBacking: NSViewRepresentable {
    func makeNSView(context: Context) -> Plate { Plate() }
    func updateNSView(_ view: Plate, context: Context) {}

    final class Plate: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            let radius = min(bounds.height, CaptureChromeLayout.glassTrackHeight) / 2
            NSColor.black.withAlphaComponent(1.0 / 255).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
    }
}

/// Keep the material centered while its frame follows the active lens.
struct CaptureGlassPlate<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.captureFloatingGlass) private var floating

    var body: some View {
        Group {
            if floating {
                material
            } else {
                material.shadow(color: .black.opacity(scheme == .dark ? 0.24 : 0.13), radius: 2.5, y: 1.5)
            }
        }.accessibilityHidden(true)
    }

    @ViewBuilder private var material: some View {
        let dark = scheme == .dark
        if reduceTransparency || contrast == .increased {
            shape.fill(Color(white: dark ? 0.18 : 0.94))
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.60), .white.opacity(0.07), .black.opacity(0.42)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                }
        } else {
            ZStack {
                // Let the system sample the background across the whole plate.
                // Tint above the material so its blur and refraction see the original colours.
                if #available(macOS 26, *) {
                    Color.clear.glassEffect(.regular, in: shape).opacity(0.93)
                } else {
                    shape.fill(.thinMaterial)
                }
                shape.fill(CaptureGlassPalette.plateTint(dark: dark))
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.33 : 0.52), .clear,
                                                           .black.opacity(0.08), .clear, .white.opacity(dark ? 0.20 : 0.38)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.65)
            }
        }
    }
}

struct CaptureToolbarMenu<Items: View, MenuLabel: View>: View {
    let title: String
    var indicator: Visibility = .hidden
    var targetWidth: CGFloat?
    @ViewBuilder let items: Items
    @ViewBuilder let label: MenuLabel

    var body: some View {
        Menu { items } label: { label }
            .menuStyle(.borderlessButton)
            .menuIndicator(indicator)
            .fixedSize()
            .tint(Color.primary.opacity(0.75))
            .frame(width: targetWidth, height: AppStyle.Size.iconButton)
            .contentShape(Rectangle())
            .modifier(IconHoverBackground())
            .appControlFocus(radius: AppStyle.Radius.control)
            .help(title)
            .accessibilityLabel(title)
    }
}

struct CaptureToolbarOverflowMenu<Items: View>: View {
    let title: String
    @ViewBuilder let items: Items

    var body: some View {
        CaptureToolbarMenu(title: title, targetWidth: AppStyle.Size.iconButton) { items } label: {
            CaptureToolbarMenuIcon(symbol: "ellipsis")
                .frame(width: AppStyle.Size.iconButton, height: AppStyle.Size.iconButton)
                .contentShape(Rectangle())
        }
    }
}

struct CaptureToolbarMenuIcon: View {
    @Environment(\.useToolbarIconCatalog) private var useCatalog
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.captureToolbarSkin) private var skin
    let symbol: String
    var size: CGFloat = AppStyle.Size.icon

    var body: some View {
        // The native borderless menu captures its label as an AppKit image.
        let color = (colorScheme == .dark ? NSColor.white : .black).withAlphaComponent(0.75)
        if useCatalog {
            Image(nsImage: InterfaceIcons.image(symbol: symbol, size: size, color: color))
        } else if skin == .cat, let art = CaptureToolbarArt.cat(symbol, dark: colorScheme == .dark) {
            Image(nsImage: art).resizable().frame(width: size, height: size)
        } else if skin == .glass {
            Image(systemName: symbol).font(.system(size: size - 1, weight: .medium)).frame(width: size, height: size)
        } else {
            Image(nsImage: InterfaceIcons.image(symbol: symbol, size: size, color: color))
        }
    }
}

extension CaptureMainToolbarItem {
    static let annotationItems: [Self] = [.select, .shape, .pen, .arrow, .text, .number, .obscure, .undo, .redo]

    var markTool: MarkTool? {
        switch self {
        case .select: .select; case .shape: .rectangle; case .pen: .pen; case .arrow: .arrow
        case .text: .text; case .number: .number; case .obscure: .mosaic
        default: nil
        }
    }

    @MainActor func available(in document: ImageDocument) -> Bool {
        switch self {
        case .undo: document.canUndo || document.commitPendingText != nil
        case .redo: document.canRedo
        default: true
        }
    }
}

struct CaptureAnnotationButton: View {
    @ObservedObject var document: ImageDocument
    let item: CaptureMainToolbarItem
    var showsToolSelection = true
    var onAnnotationToolSelected: () -> Void = {}

    var body: some View {
        if item == .shape {
            HStack(spacing: 0) {
                CaptureChromeButton(symbol: document.tool == .ellipse ? "circle" : "rectangle", title: "形状",
                           role: .tool(active: showsToolSelection && [.rectangle, .ellipse].contains(document.tool))) {
                    selectShape(document.tool == .ellipse ? .ellipse : .rectangle)
                }
                CaptureToolbarMenu(title: "选择形状", targetWidth: CaptureChromeLayout.disclosureWidth) {
                    Button("矩形") { selectShape(.rectangle) }
                    Button("椭圆") { selectShape(.ellipse) }
                } label: {
                    CaptureToolbarMenuIcon(symbol: "chevron.down", size: 12)
                        .frame(width: CaptureChromeLayout.disclosureWidth, height: AppStyle.Size.iconButton).contentShape(Rectangle())
                }
            }
        } else {
            CaptureChromeButton(symbol: item.symbol, title: item.title,
                                role: item.markTool.map { .tool(active: showsToolSelection && $0 == document.tool) } ?? .action) {
                onAnnotationToolSelected()
                if let tool = item.markTool { document.tool = tool }
                else if item == .undo { document.undo() }
                else if item == .redo { document.redo() }
            }.disabled(!item.available(in: document))
        }
    }

    private func selectShape(_ tool: MarkTool) {
        onAnnotationToolSelected()
        document.tool = tool
    }
}

@MainActor struct CaptureToolbarView: View {
    @ObservedObject var document: ImageDocument
    let onAction: (CaptureAction) -> Void
    let onCancel: () -> Void
    var onDrag: (CGPoint, Bool) -> Void = { _, _ in }
    var onResetPosition: () -> Void = {}
    /// More keeps secondary actions reachable regardless of column visibility.
    var onRefresh: (() -> Void)? = nil
    var onPrivacyCheck: (() -> Void)? = nil
    var onRadiusPreset: ((CGFloat) -> Void)? = nil
    var onCopyTranslation: (() -> Void)? = nil
    var onOpenTranslationWindow: (() -> Void)? = nil
    var onColorPicker: () -> Void = {}
    var onAnnotationToolSelected: () -> Void = {}
    @ObservedObject var presentation = CapturePresentation()
    var configuration = CaptureToolbarConfiguration()
    var skinOverride: CaptureSkin?
    var glassBackdrop: (() -> CaptureGlassBackdrop?)?
    @Environment(\.captureToolbarSkin) private var inheritedSkin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GlassState private var glassLifts: [CaptureGlassLift] = []
    @GlassState private var glassAnimating = false

    var body: some View {
        let skin = skinOverride ?? inheritedSkin
        Group {
            if skin == .glass { glassBar }
            else {
                ViewThatFits(in: .horizontal) {
                    standardBar(skin).fixedSize(horizontal: true, vertical: false)
                    ScrollView(.horizontal) { standardBar(skin) }.scrollIndicators(.hidden)
                }
            }
        }
        .modifier(CaptureSkinRoot(toolbar: skinOverride))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture-main-" + skin.rawValue)
    }

    private func standardBar(_ skin: CaptureSkin) -> some View {
        CaptureToolbar(skin: skin, placement: .canvas) {
            CaptureToolbarGrip(onDrag: onDrag, onReset: onResetPosition)
            ForEach(configuration.visibleMainItems) { regularItem($0) }
            moreMenu
        }
    }

    @ViewBuilder private func regularItem(_ item: CaptureMainToolbarItem) -> some View {
        if CaptureMainToolbarItem.annotationItems.contains(item) {
            CaptureAnnotationButton(document: document, item: item, showsToolSelection: !presentation.isColorPicking,
                                    onAnnotationToolSelected: onAnnotationToolSelected)
        } else {
            let isActive = item == .colorPicker && presentation.isColorPicking
            CaptureChromeButton(symbol: item.symbol, title: isActive ? "取消取色" : item.title,
                                role: item == .colorPicker ? .toggle(on: isActive) : .action) { perform(item) }
        }
    }

    private var selectedGlassTool: CaptureMainToolbarItem? {
        if presentation.isColorPicking { return .colorPicker }
        if document.tool == .ellipse { return .shape }
        return configuration.visibleMainItems.first { $0.markTool == document.tool }
    }

    private func chooseShape(_ tool: MarkTool) { onAnnotationToolSelected(); document.tool = tool }

    private var glassBar: some View {
        TimelineView(.animation(minimumInterval: 1 / 90, paused: !glassAnimating || reduceMotion)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let lift = reduceMotion ? 0 : glassLifts.map { $0.value(at: now) }.max() ?? 0
            glassBar(lift: lift)
        }
        .onPreferenceChange(CaptureGlassLiftPreference.self) { glassLifts = $0 }
        .task(id: glassLifts) {
            guard let end = glassLifts.map(\.lastFrame).max() else { glassAnimating = false; return }
            glassAnimating = true
            try? await Task.sleep(for: .seconds(max(0, end - ProcessInfo.processInfo.systemUptime) + 0.035))
            if !Task.isCancelled { glassAnimating = false }
        }
    }

    private func glassBar(lift: CGFloat) -> some View {
        let items = configuration.visibleMainItems
        let runs = CaptureToolbarRun.grouped(items)
        return GeometryReader { geometry in
            let wide = CaptureChromeLayout.glassWidth(items: items, cell: 50)
            let compact = CaptureChromeLayout.glassWidth(items: items, cell: 39)
            let inset = CaptureChromeLayout.glassExpansionInset
            let available = max(0, geometry.size.width - 2 * inset)
            let useWideCells = available + 0.5 >= wide
            let restingWidth = min(available, useWideCells ? wide : compact)
            let spread = min(inset, restingWidth * 0.02) * lift
            let scale = 1 + 2 * spread / max(1, restingWidth)
            CaptureToolbar(skin: .glass, placement: .expandingCanvas(lift: lift)) {
                Group {
                    if available + 0.5 >= compact {
                        glassRuns(runs, width: useWideCells ? 50 : 39, scale: scale)
                    } else {
                        ScrollView(.horizontal) {
                            GeometryReader { strip in
                                // Expand about the visible plate center, including after horizontal scrolling.
                                let left = strip.frame(in: .named("capture-glass-viewport")).minX
                                glassRuns(runs, width: 39, scale: scale)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .frame(height: CaptureChromeLayout.rowHeight)
                                    .offset(x: left * (scale - 1))
                            }.frame(width: compact + 2 * spread, height: CaptureChromeLayout.rowHeight)
                        }
                        .coordinateSpace(name: "capture-glass-viewport")
                        .scrollIndicators(.hidden)
                        .clipShape(Capsule())
                    }
                }
                .frame(width: restingWidth + 2 * spread, height: CaptureChromeLayout.rowHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.coordinateSpace(name: "capture-glass-bar")
    }

    private func glassRuns(_ runs: [CaptureToolbarRun], width: CGFloat, scale: CGFloat) -> some View {
        HStack(spacing: CaptureChromeLayout.gap * scale) {
            ForEach(runs) { run in
                HStack(spacing: CaptureChromeLayout.buttonSpacing * scale) {
                    if run.id == runs.first?.id {
                        CaptureToolbarGrip(scale: scale, onDrag: onDrag, onReset: onResetPosition)
                    }
                    if run.isDrawing {
                        CaptureGlassToolRow(items: run.items, cellWidth: width, scale: scale, selected: selectedGlassTool,
                                            ellipse: document.tool == .ellipse, backdrop: glassBackdrop,
                                            choose: { item in
                                                if item == .shape { chooseShape(document.tool == .ellipse ? .ellipse : .rectangle) }
                                                else { perform(item) }
                                            }, chooseShape: chooseShape)
                    } else {
                        ForEach(run.items) { regularItem($0).frame(width: AppStyle.Size.iconButton * scale) }
                    }
                    if run.id == runs.last?.id { moreMenu.frame(width: AppStyle.Size.iconButton * scale) }
                }
            }
        }
        .padding(.horizontal, AppStyle.Space.sm * scale)
    }

    private var moreMenu: some View {
        CaptureToolbarOverflowMenu(title: "更多操作") {
            ForEach(configuration.normalized.mainItems.filter { configuration.hiddenMainItems.contains($0) }) { item in
                if item == .shape {
                    Menu(item.title) {
                        Button("矩形") { onAnnotationToolSelected(); document.tool = .rectangle }
                        Button("椭圆") { onAnnotationToolSelected(); document.tool = .ellipse }
                    }
                } else {
                    Button { perform(item) } label: {
                        Label {
                            Text(item == .colorPicker && presentation.isColorPicking ? "取消取色" : item.title)
                        } icon: { CaptureSkinGlyph(symbol: item.symbol) }
                    }
                        .disabled(!item.available(in: document))
                }
            }
            if !configuration.hiddenMainItems.isEmpty { Divider() }
            if let onPrivacyCheck { Button("重新检查隐私", action: onPrivacyCheck) }
            Button("文字识别") { onAction(.ocr) }
            Button(presentation.translationActionTitle) { onAction(.translate) }
            if presentation.hasTranslationOverlay {
                if let onCopyTranslation { Button("复制译文") { onCopyTranslation() } }
                if let onOpenTranslationWindow { Button("在翻译窗口中打开") { onOpenTranslationWindow() } }
            }
            if let onRefresh { Button("刷新截图") { onRefresh() } }
            if let onRadiusPreset {
                Menu("截图圆角") {
                    ForEach([0, 8, 16, 24, 32, 48, 64, 80], id: \.self) { radius in
                        Button(radius == 0 ? "无圆角" : "\(radius) pt") { onRadiusPreset(CGFloat(radius)) }
                    }
                }
            }
            Button("在编辑窗口中打开（合并标注）") { onAction(.edit) }
            Button("工具栏归位") { onResetPosition() }
        }
    }

    private func perform(_ item: CaptureMainToolbarItem) {
        if CaptureMainToolbarItem.annotationItems.contains(item) { onAnnotationToolSelected() }
        if let tool = item.markTool { document.tool = tool; return }
        switch item {
        case .undo: document.undo(); case .redo: document.redo()
        case .pin: onAction(.pin); case .save: onAction(.save); case .copy: onAction(.copy); case .cancel: onCancel()
        case .scrollCapture: onAction(.scrollCapture); case .recording: onAction(.recording)
        case .colorPicker: onColorPicker()
        default: break
        }
    }
}

struct CaptureAnnotationOptionsView: View {
    @ObservedObject var document: ImageDocument
    var skinOverride: CaptureSkin?
    var floatingPanel = false
    var mainToolbarFrame: (() -> CGRect?)?
    var glassBackdrop: (() -> CaptureGlassBackdrop?)?
    var body: some View {
        AnnotationOptions(document: document).fixedSize()
            .modifier(CaptureFloatingToolbarInsets(floating: floatingPanel))
            .modifier(KeyboardFocusPresentation(navigationOnly: true))
            .coordinateSpace(name: "capture-option-bar")
            .environment(\.captureOptionBackdrop, glassBackdrop)
            .environment(\.captureOptionMainFrame, mainToolbarFrame)
            .modifier(CaptureSkinRoot(toolbar: skinOverride))
    }
}

struct CaptureSideToolbar: View {
    @ObservedObject var presentation: CapturePresentation
    let onAction: (CaptureAction) -> Void
    let onRefresh: () -> Void
    var configuration = CaptureToolbarConfiguration()
    var skinOverride: CaptureSkin?
    var glassBackdrop: (() -> CaptureGlassBackdrop?)?
    @Environment(\.captureToolbarSkin) private var inheritedSkin

    var body: some View {
        let controls = configuration.visibleSideItems.map(control)
        Group {
            if (skinOverride ?? inheritedSkin) == .glass {
                CaptureGlassSideRail(controls: controls, backdrop: glassBackdrop)
            } else {
                VStack(spacing: CaptureChromeLayout.gap) {
                    ForEach(controls) { control in
                        CaptureChromeButton(symbol: control.id.symbol, title: control.title, role: control.role,
                                            action: control.action)
                            .disabled(!control.enabled)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CaptureToolbarSurface())
            }
        }
        .modifier(CaptureSkinRoot(toolbar: skinOverride))
        .modifier(KeyboardFocusPresentation(navigationOnly: true))
    }

    private func control(_ item: CaptureSideToolbarItem) -> CaptureSideControl {
        switch item {
        case .radius:
            CaptureSideControl(id: item, title: item.title, role: .popover(open: presentation.isRadiusPopoverPresented),
                               enabled: !presentation.isRefreshing) {
                presentation.isRadiusPopoverPresented.toggle()
            }
        case .ocr:
            CaptureSideControl(id: item, title: item.title) { onAction(.ocr) }
        case .translate:
            CaptureSideControl(id: item, title: presentation.translationActionTitle,
                               role: .toggle(on: presentation.isTranslationOverlayVisible || presentation.isTranslating),
                               enabled: !presentation.isRefreshing && !presentation.isTranslating) {
                onAction(.translate)
            }
        case .refresh:
            CaptureSideControl(id: item, title: presentation.isRefreshing ? "正在刷新截图" : item.title,
                               enabled: !presentation.isRefreshing) {
                presentation.isRadiusPopoverPresented = false
                onRefresh()
            }
        }
    }

}

typealias CaptureSideToolbarHost = NSHostingView<CaptureSideToolbar>

/// Hosted inside the capture window so screen-saver window ordering cannot intercept its input.
struct CaptureRadiusOptionsView: View {
    @ObservedObject var presentation: CapturePresentation
    var skinOverride: CaptureSkin?
    private var roundedRadius: Binding<CGFloat> {
        Binding(get: { presentation.cornerRadius },
                set: { presentation.cornerRadius = min(80, max(0, $0.rounded())) })
    }
    var body: some View {
        ControlSlider(value: roundedRadius, range: 0...80, label: "截图圆角半径")
            .padding(.horizontal, AppStyle.Space.md).frame(width: CaptureChromeLayout.radiusSize.width, height: CaptureChromeLayout.radiusSize.height)
            .modifier(CaptureToolbarSurface())
            .modifier(CaptureSkinRoot(toolbar: skinOverride))
            .onExitCommand { presentation.isRadiusPopoverPresented = false }
    }
}
