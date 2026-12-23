import SwiftUI

enum CaptureSkin: String, Codable, CaseIterable, Identifiable {
    case system, glass, cat

    var id: Self { self }

    static let toolbarChoices = allCases

    var title: String {
        switch self {
        case .system: "系统默认"
        case .glass: "液态玻璃"
        case .cat: "奶油橘猫"
        }
    }
}

/// Shared by the editable screenshot selection and the finished recording preview.
struct CaptureSelectionBorder {
    static let defaultHex = "#2F80E7"
    let skin: CaptureSkin
    let hex: String

    var color: NSColor {
        if hex.caseInsensitiveCompare(Self.defaultHex) != .orderedSame { return PinAppearance.color(hex) }
        switch skin {
        case .system: return PinAppearance.color(hex)
        case .glass: return NSColor(white: 0.98, alpha: 0.94)
        case .cat: return NSColor(srgbRed: 1, green: 0.86, blue: 0.66, alpha: 1)
        }
    }

    var outerWidth: CGFloat { skin == .system ? 1 : skin == .glass ? 2.2 : 3 }

    func draw(_ stroke: (NSColor, CGFloat) -> Void) {
        if skin != .system {
            let outline = skin == .glass ? NSColor.black.withAlphaComponent(0.42) : NSColor(srgbRed: 0.47, green: 0.32, blue: 0.21, alpha: 0.85)
            stroke(outline, outerWidth)
        }
        stroke(color, skin == .cat ? 1.8 : 1)
    }
}

private enum ToolbarSkinKey: EnvironmentKey { static let defaultValue = CaptureSkin.system }

extension EnvironmentValues {
    var captureToolbarSkin: CaptureSkin {
        get { self[ToolbarSkinKey.self] }
        set { self[ToolbarSkinKey.self] = newValue }
    }
}
