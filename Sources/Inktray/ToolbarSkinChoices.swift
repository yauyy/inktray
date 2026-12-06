import SwiftUI

struct ToolbarSkinChoices: View {
    @Binding var selection: CaptureSkin
    @FocusState private var focused: CaptureSkin?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: AppStyle.Space.sm) {
            Text("操作栏样式").font(AppStyle.Fonts.heading).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppStyle.Space.sm) { choices(compactRow: false) }
                    .frame(minWidth: 352)
                VStack(spacing: 6) { choices(compactRow: true) }
            }
        }
        .padding(.vertical, AppStyle.Space.lg)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("操作栏样式")
    }

    private func choices(compactRow: Bool) -> some View {
        ForEach(Array(CaptureSkin.toolbarChoices.enumerated()), id: \.element) { index, skin in
            let selected = selection == skin
            let shape = RoundedRectangle(cornerRadius: AppStyle.Radius.control, style: .continuous)
            Button { selection = skin } label: {
                let layout = compactRow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    ToolbarThumbnail(skin: skin)
                        .frame(maxWidth: compactRow ? 176 : .infinity)
                        .frame(height: compactRow ? 53 : 72)
                    HStack(spacing: 4) {
                        Text(skin.title)
                            .font(AppStyle.Fonts.compact.weight(selected ? .semibold : .regular))
                            .foregroundStyle(.primary).fixedSize()
                        Spacer(minLength: 0)
                        if selected {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(AppStyle.accent)
                        }
                    }
                    .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 31)
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(selected ? AppStyle.accent : Color.primary.opacity(0.16),
                                       lineWidth: selected ? 1.7 : 0.7)
                        .allowsHitTesting(false)
                }
                .contentShape(shape)
                .modifier(KeyboardFocusOutline(focused: focused == skin, radius: AppStyle.Radius.control))
            }
            .buttonStyle(.plain)
            .interactivePointer()
            .focusable(interactions: .edit)
            .focused($focused, equals: skin)
            .focusEffectDisabled()
            .onKeyPress(keys: [.return, .space]) { _ in
                guard enabled else { return .ignored }
                selection = skin
                return .handled
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
                guard enabled else { return .ignored }
                let skins = CaptureSkin.toolbarChoices
                let step = [.leftArrow, .upArrow].contains(key.key) ? -1 : 1
                let next = skins[(index + step + skins.count) % skins.count]
                focused = next
                selection = next
                return .handled
            }
            .accessibilityLabel("操作栏样式，" + skin.title)
            .accessibilityIdentifier("toolbar-skin-choice-" + skin.rawValue)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

private struct ToolbarThumbnail: View {
    let skin: CaptureSkin
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private var dark: Bool { scheme == .dark }

    var body: some View {
        GeometryReader { proxy in
            let scale = min(1, max(0, proxy.size.width - 10) / 158)
            ZStack {
                wallpaper
                if skin == .glass, let coast = CaptureToolbarArt.coast {
                    Image(nsImage: coast).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .overlay(Color.black.opacity(dark ? 0.32 : 0.16))
                }
                Group {
                    if skin == .glass {
                        HStack(spacing: 3) { drawingTools; actions }
                            .padding(.horizontal, 5).frame(height: 32)
                            .modifier(CaptureToolbarSurface(glassTrackHeight: 27))
                    } else {
                        HStack(spacing: 1) { drawingTools; actions }
                            .padding(.horizontal, 5).frame(height: 32)
                            .modifier(CaptureToolbarSurface(cornerRadius: 7))
                    }
                }
                .environment(\.captureToolbarSkin, skin)
                .fixedSize().scaleEffect(scale)
                .shadow(color: skin == .glass ? .clear : .black.opacity(dark ? 0.21 : 0.13), radius: 2.5, y: 2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var drawingTools: some View {
        HStack(spacing: 1) {
            CaptureSkinGlyph(symbol: "grip", size: skin == .cat ? 11 : 10)
                .foregroundStyle(Color.primary.opacity(0.48)).frame(width: skin == .cat ? 16 : 10, height: 24)
                .overlay(alignment: .top) {
                    if skin == .cat, let cat = CaptureToolbarArt.perched {
                        Image(nsImage: cat).resizable().scaledToFit().frame(width: 26, height: 12)
                            .offset(y: -8)
                    }
                }
            glyph("cursorarrow")
            CaptureSkinGlyph(symbol: "rectangle", size: 14, selected: true)
                .foregroundStyle(skin == .glass ? CaptureGlassPalette.selectedInk(dark: dark, increasedContrast: contrast == .increased) :
                                 skin == .cat ? Color.brown : AppStyle.accent)
                .frame(width: skin == .glass ? 39 : 23, height: skin == .glass ? 23 : 22)
                .background { selectedTool }
            glyph("pencil")
        }
    }

    private var actions: some View {
        HStack(spacing: 1) { glyph("document.on.document"); glyph("ellipsis", width: 14) }
    }

    private func glyph(_ name: String, width: CGFloat = 18) -> some View {
        CaptureSkinGlyph(symbol: name, size: 14)
            .foregroundStyle(Color.primary.opacity(skin == .glass ? 0.95 : 0.77))
            .frame(width: width, height: 24)
    }

    @ViewBuilder private var selectedTool: some View {
        switch skin {
        case .system:
            RoundedRectangle(cornerRadius: 5).fill(AppStyle.accent.opacity(0.12))
        case .glass:
            Capsule().fill(CaptureGlassPalette.restingFill(dark: dark, increasedContrast: contrast == .increased))
        case .cat:
            let shape = RoundedRectangle(cornerRadius: 5)
            shape.fill(LinearGradient(colors: [Color(red: 0.98, green: 0.79, blue: 0.58),
                                               Color(red: 0.91, green: 0.66, blue: 0.42)],
                                      startPoint: .top, endPoint: .bottom))
                .overlay { shape.strokeBorder(Color.brown.opacity(0.45), lineWidth: 0.7) }
        }
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: dark ? [Color(red: 0.16, green: 0.24, blue: 0.29),
                                           Color(red: 0.12, green: 0.19, blue: 0.22)] :
                                         [Color(red: 0.79, green: 0.88, blue: 0.9),
                                          Color(red: 0.91, green: 0.92, blue: 0.85)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                var shoreline = Path()
                shoreline.move(to: CGPoint(x: 0, y: size.height * 0.72))
                shoreline.addQuadCurve(to: CGPoint(x: size.width, y: size.height * 0.24),
                                       control: CGPoint(x: size.width * 0.48, y: size.height * 0.91))
                shoreline.addLine(to: CGPoint(x: size.width, y: size.height))
                shoreline.addLine(to: CGPoint(x: 0, y: size.height))
                shoreline.closeSubpath()
                context.fill(shoreline, with: .color(Color(red: 0.30, green: 0.53, blue: 0.57).opacity(dark ? 0.22 : 0.21)))
            }
        }
    }
}
