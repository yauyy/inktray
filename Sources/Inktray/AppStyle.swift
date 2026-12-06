import SwiftUI

/// Shared dimensions are in macOS points. Captured content and its handles keep their own geometry.
enum AppStyle {
    static let accent = Color(red: 8/255, green: 127/255, blue: 1)
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let card = Color(nsColor: .controlBackgroundColor)

    enum Fonts {
        static let bodyPointSize: CGFloat = 13
        static let headingPointSize: CGFloat = 16
        static let compactPointSize: CGFloat = 12
        static let captionPointSize: CGFloat = 11
        static let readingPointSize: CGFloat = 16
        static let title = Font.system(size: 24, weight: .semibold)
        static let heading = Font.system(size: headingPointSize, weight: .semibold)
        static let body = Font.system(size: bodyPointSize)
        static let button = Font.system(size: bodyPointSize, weight: .medium)
        static let compact = Font.system(size: compactPointSize)
        static let caption = Font.system(size: captionPointSize)
        static let reading = Font.system(size: readingPointSize)
    }

    enum Radius {
        static let small: CGFloat = 5
        static let control: CGFloat = 8
        static let panel: CGFloat = 12
    }

    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let page: CGFloat = 24
    }

    enum Size {
        static let control: CGFloat = 34
        static let iconButton: CGFloat = 32
        static let icon: CGFloat = 18
    }
}
