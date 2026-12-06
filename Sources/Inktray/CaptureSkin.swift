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

private enum ToolbarSkinKey: EnvironmentKey { static let defaultValue = CaptureSkin.system }

extension EnvironmentValues {
    var captureToolbarSkin: CaptureSkin {
        get { self[ToolbarSkinKey.self] }
        set { self[ToolbarSkinKey.self] = newValue }
    }
}
