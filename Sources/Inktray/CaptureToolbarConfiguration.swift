import Foundation

enum CaptureMainToolbarItem: String, Codable, CaseIterable, Identifiable {
    case select, shape, pen, arrow, text, number, obscure, colorPicker, scrollCapture, recording, undo, redo, pin, save, cancel, copy
    static let additionalMediaItems: Set<CaptureMainToolbarItem> = [.scrollCapture, .recording]
    var id: String { rawValue }
    var title: String {
        switch self {
        case .select: "选择"; case .shape: "形状"; case .pen: "画笔"; case .arrow: "箭头"
        case .text: "文字"; case .number: "序号"; case .obscure: "涂抹"; case .colorPicker: "取色"
        case .undo: "撤销"; case .redo: "重做"; case .pin: "贴图"; case .save: "保存"
        case .cancel: "取消截图"; case .copy: "复制"
        case .scrollCapture: "长截图"; case .recording: "视频录制"
        }
    }
    var symbol: String {
        switch self {
        case .select: "cursorarrow"; case .shape: "rectangle"; case .pen: "pencil"; case .arrow: "arrow.up.right"
        case .text: "textformat"; case .number: "1.circle"; case .obscure: "paintbrush.pointed.fill"; case .colorPicker: "eyedropper"
        case .undo: "arrow.uturn.backward"; case .redo: "arrow.uturn.forward"; case .pin: "pin"
        case .save: "square.and.arrow.down"; case .cancel: "xmark"; case .copy: "document.on.document"
        case .scrollCapture: "scroll"; case .recording: "video"
        }
    }
}

enum CaptureSideToolbarItem: String, Codable, CaseIterable, Identifiable {
    case radius, ocr, translate, refresh
    var id: String { rawValue }
    var title: String {
        switch self { case .radius: "截图圆角"; case .ocr: "文字识别"; case .translate: "截图翻译"; case .refresh: "刷新截图" }
    }
    var symbol: String {
        switch self { case .radius: "app"; case .ocr: "text.viewfinder"; case .translate: "character.bubble"; case .refresh: "arrow.triangle.2.circlepath" }
    }
}

/// Order and visibility are separate so hiding a control never loses its place.
/// Unknown persisted identifiers are skipped to keep settings forward-compatible.
struct CaptureToolbarConfiguration: Codable, Equatable {
    var mainItems: [CaptureMainToolbarItem]
    var sideItems: [CaptureSideToolbarItem]
    var hiddenMainItems: Set<CaptureMainToolbarItem>
    var hiddenSideItems: Set<CaptureSideToolbarItem>

    init(mainItems: [CaptureMainToolbarItem] = CaptureMainToolbarItem.allCases,
         sideItems: [CaptureSideToolbarItem] = CaptureSideToolbarItem.allCases,
         hiddenMainItems: Set<CaptureMainToolbarItem> = [],
         hiddenSideItems: Set<CaptureSideToolbarItem> = []) {
        self.mainItems = mainItems; self.sideItems = sideItems
        self.hiddenMainItems = hiddenMainItems; self.hiddenSideItems = hiddenSideItems
    }

    var normalized: Self {
        var result = self
        // Insert the new tool beside long capture without disturbing existing placements.
        if !result.mainItems.contains(.colorPicker), let longCaptureIndex = result.mainItems.firstIndex(of: .scrollCapture) {
            result.mainItems.insert(.colorPicker, at: longCaptureIndex)
        }
        var mainSeen = Set<CaptureMainToolbarItem>(), sideSeen = Set<CaptureSideToolbarItem>()
        result.mainItems = (result.mainItems + CaptureMainToolbarItem.allCases).filter { mainSeen.insert($0).inserted }
        result.sideItems = (sideItems + CaptureSideToolbarItem.allCases).filter { sideSeen.insert($0).inserted }
        return result
    }
    var visibleMainItems: [CaptureMainToolbarItem] { normalized.mainItems.filter { !hiddenMainItems.contains($0) } }
    var visibleSideItems: [CaptureSideToolbarItem] { normalized.sideItems.filter { !hiddenSideItems.contains($0) } }

    private enum CodingKeys: String, CodingKey { case mainItems, sideItems, hiddenMainItems, hiddenSideItems }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mainItems = ((try? values.decode([String].self, forKey: .mainItems)) ?? []).compactMap(CaptureMainToolbarItem.init(rawValue:))
        sideItems = ((try? values.decode([String].self, forKey: .sideItems)) ?? []).compactMap(CaptureSideToolbarItem.init(rawValue:))
        hiddenMainItems = Set(((try? values.decode([String].self, forKey: .hiddenMainItems)) ?? []).compactMap(CaptureMainToolbarItem.init(rawValue:)))
        hiddenSideItems = Set(((try? values.decode([String].self, forKey: .hiddenSideItems)) ?? []).compactMap(CaptureSideToolbarItem.init(rawValue:)))
        self = normalized
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        let configuration = normalized
        try values.encode(configuration.mainItems.map(\.rawValue), forKey: .mainItems)
        try values.encode(configuration.sideItems.map(\.rawValue), forKey: .sideItems)
        try values.encode(configuration.mainItems.filter { hiddenMainItems.contains($0) }.map(\.rawValue), forKey: .hiddenMainItems)
        try values.encode(configuration.sideItems.filter { hiddenSideItems.contains($0) }.map(\.rawValue), forKey: .hiddenSideItems)
    }
}
