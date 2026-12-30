import SwiftUI

/// Shared dimensions are in macOS points on a strict 4/8pt grid.
/// Captured content and its handles keep their own geometry.
enum AppStyle {
    static let accent = Color(red: 8/255, green: 127/255, blue: 1)
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)

    enum Surface {
        static let canvas = Color(nsColor: .windowBackgroundColor)
        static let card = Color(nsColor: .controlBackgroundColor)
        static let input = Color(nsColor: .textBackgroundColor)

        static func recessed(_ scheme: ColorScheme) -> Color {
            Color.primary.opacity(scheme == .dark ? 0.05 : 0.03)
        }

        static func control(highlighted: Bool = false, pressed: Bool = false, enabled: Bool = true) -> Color {
            let alpha: Double = !enabled ? 0.035 : pressed ? 0.12 : highlighted ? 0.08 : 0.045
            return Color.primary.opacity(alpha)
        }

        static func rowSelection(selected: Bool, hovered: Bool) -> Color {
            if selected { return AppStyle.accent.opacity(0.14) }
            if hovered { return Color.primary.opacity(0.045) }
            return .clear
        }
    }

    enum Border {
        static func subtle(_ contrast: ColorSchemeContrast = .standard) -> Color {
            Color.primary.opacity(contrast == .increased ? 0.36 : 0.085)
        }

        static func control(_ contrast: ColorSchemeContrast = .standard) -> Color {
            Color.primary.opacity(contrast == .increased ? 0.44 : 0.12)
        }

        static let focused = Color(nsColor: .keyboardFocusIndicatorColor)
    }

    enum Fonts {
        static let titlePointSize: CGFloat = 20
        static let headingPointSize: CGFloat = 15
        static let readingPointSize: CGFloat = 15
        static let bodyPointSize: CGFloat = 13
        static let compactPointSize: CGFloat = 12
        static let captionPointSize: CGFloat = 11
        static let readingLineSpacing: CGFloat = 4

        static let title = Font.system(size: titlePointSize, weight: .semibold)
        static let heading = Font.system(size: headingPointSize, weight: .semibold)
        static let section = Font.system(size: compactPointSize, weight: .semibold)
        static let body = Font.system(size: bodyPointSize)
        static let button = Font.system(size: bodyPointSize, weight: .medium)
        static let compact = Font.system(size: compactPointSize)
        static let caption = Font.system(size: captionPointSize)
        static let reading = Font.system(size: readingPointSize)
    }

    enum Radius {
        static let small: CGFloat = 4
        static let inner: CGFloat = 6
        static let control: CGFloat = 8
        static let panel: CGFloat = 12
        static let pill: CGFloat = 16
    }

    /// Strict 4/8pt spacing scale: 4 / 8 / 12 / 16 / 24 / 32 / 48.
    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 48
        static let page: CGFloat = 24
    }

    enum Size {
        static let control: CGFloat = 32
        static let iconButton: CGFloat = 32
        static let header: CGFloat = 48
        static let iconSmall: CGFloat = 12
        static let iconMedium: CGFloat = 16
        static let icon: CGFloat = 18
    }
}
