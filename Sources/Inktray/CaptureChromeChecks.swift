import AppKit

enum CaptureChromeChecks {
    static func run() throws -> [String: Any] {
        let configurationChecks = try checkConfiguration()
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let selected = CGRect(x: 400, y: 200, width: 600, height: 350)
        let toolbar = CaptureChromeLayout.toolbar(selection: selected, bounds: bounds, manualOrigin: nil)
        try require(toolbar.minY == selected.maxY + 10, "Main toolbar is not ten points below the capture")
        let options = CaptureChromeLayout.options(toolbar: toolbar, selection: selected, bounds: bounds)
        try require(options.minY == toolbar.maxY + 6, "Options must be outside the main row instead of creating a blank gap")
        try require(options.maxX == toolbar.maxX, "The wider options host must not extend into the right-side column")
        let side = CaptureChromeLayout.side(selection: selected, bounds: bounds)
        try require(side.minX == selected.maxX + 6 && side.minY == selected.minY, "Side toolbar does not follow the capture edge")
        for anchor in [side, CGRect(x:bounds.maxX-50,y:8,width:42,height:166), CGRect(x:8,y:bounds.maxY-174,width:42,height:166)] {
            let radius = CaptureChromeLayout.radius(side:anchor,bounds:bounds)
            try require(abs(radius.midY - (anchor.minY + 26)) < 0.01,
                        "Radius slider panel is not centered on the first side button")
            try require(bounds.insetBy(dx:8,dy:8).contains(radius) && !radius.intersects(anchor),
                        "Radius slider escaped the display or covered its source button")
            try require(abs(radius.minX - anchor.maxX - 6) < 0.01 || abs(anchor.minX - radius.maxX - 6) < 0.01,
                        "Radius panel spacing differs from the other capture controls")
        }
        let bottom = CGRect(x: 750, y: 650, width: 500, height: 240)
        let topBar = CaptureChromeLayout.toolbar(selection: bottom, bounds: bounds, manualOrigin: nil)
        try require(topBar.maxY == bottom.minY - 10, "Toolbar should flip above a bottom-edge capture")
        let topOptions = CaptureChromeLayout.options(toolbar: topBar, selection: bottom, bounds: bounds)
        try require(topOptions.maxY == topBar.minY - 6, "Options should flip together with the main bar")
        for origin in [CGPoint(x: -400, y: -90), CGPoint(x: 2000, y: 1400), CGPoint(x: 320, y: 500)] {
            let dragged = CaptureChromeLayout.toolbar(selection: selected, bounds: bounds, manualOrigin: origin)
            try require(bounds.insetBy(dx: 8, dy: 8).contains(dragged), "Dragged toolbar escaped the screen")
            let options = CaptureChromeLayout.options(toolbar: dragged, selection: selected, bounds: bounds)
            try require(bounds.insetBy(dx: 8, dy: 8).contains(options) && !options.intersects(dragged), "Options overlap the dragged toolbar or escape the screen")
        }
        let edge = CGRect(x: 1250, y: 20, width: 180, height: 600)
        try require(CaptureChromeLayout.side(selection: edge, bounds: bounds).maxX == edge.minX - 6, "Right-edge side toolbar should flip to the left")
        let secondScreen = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let retinaScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let full = CaptureChromeLayout.toolbar(selection: secondScreen, bounds: secondScreen, manualOrigin: nil)
        try require(secondScreen.insetBy(dx: 8, dy: 8).contains(full), "Full-screen toolbar is unreachable")
        var arrangementsChecked = 0
        let displays = [bounds, secondScreen, retinaScreen]
        for display in displays {
            for size in [CGSize(width:20,height:20), CGSize(width:60,height:40), CGSize(width:120,height:80)] {
                let xs: [CGFloat] = [8, (display.width-size.width)/2, display.width-8-size.width]
                let ys: [CGFloat] = [8, (display.height-size.height)/2, display.height-8-size.height]
                for x in xs { for y in ys {
                    let selection = CGRect(origin:CGPoint(x:x,y:y),size:size)
                    let anchor = CaptureChromeLayout.side(selection:selection,bounds:display)
                    let origins: [CGPoint?] = [nil, CGPoint.zero, CGPoint(x:display.width,y:display.height), anchor.origin]
                    for origin in origins {
                        let frames = CaptureChromeLayout.arrange(selection:selection,bounds:display,manualOrigin:origin)
                        try check(frames, in:display)
                        try require(frames.side == anchor, "Small-selection side column moved away from its selection to evade a lower row")
                        try require(frames.side.minY <= max(8,selection.minY), "Side column was pushed below the selection")
                        arrangementsChecked += 1
                    }
                } }
            }
            let full = CaptureChromeLayout.arrange(selection:display,bounds:display,manualOrigin:nil)
            try check(full,in:display)
            arrangementsChecked += 1
        }
        // This top-left selection used to place the radius panel directly over
        // the options row, hiding the brush menu. Check nearby placements too,
        // including dragged main rows and the opposite screen edge.
        var radiusArrangementsChecked = 0
        for display in displays {
            for x: CGFloat in [20, 100, 180, 260, 340, 420, 500] {
                for y: CGFloat in [50, 100, 150, display.height - 80] {
                    let selection = CGRect(x:x,y:y,width:60,height:40)
                    let anchor = CaptureChromeLayout.side(selection:selection,bounds:display)
                    let origins: [CGPoint?] = [nil, CGPoint(x:x,y:y), CGPoint(x:display.width-50,y:display.height-50)]
                    for origin in origins {
                        let frames = CaptureChromeLayout.arrange(selection:selection,bounds:display,manualOrigin:origin)
                        try check(frames,in:display)
                        try require(frames.side == anchor, "Reserving the radius panel moved the selection-side column")
                        radiusArrangementsChecked += 1
                    }
                }
            }
        }
        let smallCenter = CGRect(x:700,y:200,width:60,height:40)
        let centerFrames = CaptureChromeLayout.arrange(selection:smallCenter,bounds:bounds,manualOrigin:nil)
        try require(centerFrames.toolbar.minY == smallCenter.maxY + 10,
                    "An unobstructed small capture lost its ten-point toolbar gap")
        try require(centerFrames.options.maxX == centerFrames.toolbar.maxX,
                    "Small capture options protrude beyond the main toolbar into its side column")
        try checkGlassRows(in: bounds, selections: [selected, bottom])
        return ["mainRowGapPoints": 10, "optionsOutsideMainRow": "passed", "bottomEdgeFlip": "passed",
                "dragClampsToDisplay": "passed", "sideToolbarFollowsSelection": "passed", "fullDisplayControlsReachable": "passed",
                "smallSelectionJointArrangements": arrangementsChecked, "sideColumnRemainsAnchored": "passed",
                "optionsRightEdgeAligned": "passed", "toolChangesKeepReservedLayout": "passed",
                "glassRowsCenterAndVisibleGaps": "passed",
                "radiusPanelAlignedWithSourceButton": "passed", "radiusPanelEdgeFlipAndGap": "passed",
                "radiusPanelJointArrangements": radiusArrangementsChecked,
                "radiusPanelDoesNotCoverMainOrOptions": "passed", "toolbarConfiguration": configurationChecks]
    }

    private static func checkGlassRows(in bounds: CGRect, selections: [CGRect]) throws {
        for selection in selections {
            let frames = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, skin: .glass)
            let plate = frames.toolbar.insetBy(dx: 0, dy: CaptureChromeLayout.glassVerticalInset)
            let below = plate.midY > selection.midY
            let selectionGap = below ? plate.minY - selection.maxY : selection.minY - plate.maxY
            try require(selectionGap == 10, "Glass toolbar did not use the visible edge for its selection gap")
            for width: CGFloat in [380, 517] {
                let host = frames.optionsHost(size: CGSize(width: width, height: 40), skin: .glass)
                let rowGap = below ? host.minY - plate.maxY : plate.minY - host.maxY
                try require(rowGap == 6 && host.midX == plate.midX, "Glass options do not align with the visible main plate")
                try require(frames.options.width == 660 && frames.options.contains(host) && host.width == width,
                            "Glass options captured the transparent area reserved for other tools")
            }
        }
        let corner = CGRect(x: 80, y: 95, width: 60, height: 40)
        for origin: CGPoint? in [nil, .zero, CGPoint(x: bounds.maxX, y: bounds.maxY)] {
            let frames = CaptureChromeLayout.arrange(selection: corner, bounds: bounds, manualOrigin: origin, skin: .glass)
            let host = frames.optionsHost(size: CGSize(width: 517, height: 40), skin: .glass)
            try require(bounds.insetBy(dx: 8, dy: 8).contains(frames.options) && frames.options.contains(host) &&
                        !frames.side.intersects(frames.options) && !frames.radius.intersects(frames.options) &&
                        !frames.toolbar.intersects(host), "Edge placement obstructed the glass toolbar or its options")
        }
    }

    private static func checkConfiguration() throws -> [String: Any] {
        let defaults = CaptureToolbarConfiguration()
        try require(defaults.hiddenMainItems.isEmpty && defaults.visibleMainItems.contains(.scrollCapture) &&
                    defaults.visibleMainItems.contains(.recording) && defaults.visibleMainItems.contains(.colorPicker) &&
                    defaults.mainItems.last == .copy,
                    "Capture actions are not visible by default, or copy lost its final position")
        let legacy = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: Data("{}".utf8))
        try require(legacy == defaults, "Missing toolbar configuration fields do not retain legacy defaults")
        let legacyDefaultOrder = defaults.mainItems.filter { $0 != .colorPicker }
        let legacyDefaultData = try JSONSerialization.data(withJSONObject: ["mainItems": legacyDefaultOrder.map(\.rawValue)])
        let migratedDefaults = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: legacyDefaultData)
        try require(migratedDefaults == defaults, "An older default toolbar did not add the color picker before long capture")
        let legacyCustomData = Data(#"{"mainItems":["recording","copy","scrollCapture","undo"]}"#.utf8)
        let migratedCustom = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: legacyCustomData)
        try require(Array(migratedCustom.mainItems.prefix(5)) == [.recording, .copy, .colorPicker, .scrollCapture, .undo],
                    "Adding the color picker moved existing items in a customized toolbar")
        let trailingColorPicker = legacyDefaultOrder + [.colorPicker]
        let trailingData = try JSONSerialization.data(withJSONObject: ["mainItems": trailingColorPicker.map(\.rawValue)])
        let trailing = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: trailingData)
        try require(trailing.mainItems == trailingColorPicker, "An explicitly placed color picker moved from the end of the toolbar")
        let persisted = Data(#"{"mainItems":["copy","future-main","copy","shape","select"],"sideItems":["translate","radius","future-side","refresh","translate"],"hiddenMainItems":["undo","future-main","shape"],"hiddenSideItems":["ocr","future-side"]}"#.utf8)
        let decoded = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: persisted)
        try require(Array(decoded.mainItems.prefix(3)) == [.copy, .shape, .select] && Set(decoded.mainItems).count == CaptureMainToolbarItem.allCases.count,
                    "Toolbar order lost known identifiers, duplicates, or newly added controls")
        try require(decoded.visibleMainItems.prefix(2).elementsEqual([.copy, .select]) && !decoded.visibleMainItems.contains(.undo),
                    "Hidden main items lost their order or remained visible")
        try require(decoded.visibleSideItems == [.translate, .radius, .refresh], "Side toolbar order or visibility was not restored")
        let roundTrip = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: JSONEncoder().encode(decoded))
        try require(roundTrip == decoded && roundTrip.mainItems.contains(.shape), "Saving toolbar visibility discarded the hidden control's position")
        try require(decoded.visibleMainItems.contains(.scrollCapture) && decoded.visibleMainItems.contains(.recording),
                    "A legacy toolbar still implicitly hides newly available capture modes")
        try require(decoded.visibleMainItems.contains(.colorPicker), "Older toolbar settings hide the new color picker")
        var hiddenColorPicker = defaults
        hiddenColorPicker.mainItems = [.colorPicker] + defaults.mainItems.filter { $0 != .colorPicker }
        hiddenColorPicker.hiddenMainItems = [.colorPicker]
        let savedColorPicker = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: JSONEncoder().encode(hiddenColorPicker))
        try require(savedColorPicker == hiddenColorPicker && savedColorPicker.mainItems.first == .colorPicker &&
                    !savedColorPicker.visibleMainItems.contains(.colorPicker) &&
                    CaptureChromeLayout.toolbarSize.width - CaptureChromeLayout.toolbarSize(configuration: savedColorPicker).width == 34,
                    "The color picker lost its order or visibility, or the toolbar reserved the wrong width")
        var hiddenMedia = defaults
        hiddenMedia.mainItems.removeAll { $0 == .recording }
        hiddenMedia.mainItems.insert(.recording, at: 0)
        hiddenMedia.hiddenMainItems = CaptureMainToolbarItem.additionalMediaItems
        let savedMedia = try JSONDecoder().decode(CaptureToolbarConfiguration.self, from: JSONEncoder().encode(hiddenMedia))
        try require(savedMedia == hiddenMedia && savedMedia.mainItems.first == .recording &&
                    !savedMedia.visibleMainItems.contains(.scrollCapture) && !savedMedia.visibleMainItems.contains(.recording),
                    "Explicitly hiding or reordering capture modes is not preserved after saving")
        let repaired = CaptureToolbarConfiguration(mainItems: [.copy, .copy], sideItems: [.refresh, .refresh]).normalized
        try require(repaired.mainItems.first == .copy && Set(repaired.mainItems).count == repaired.mainItems.count && repaired.mainItems.count == CaptureMainToolbarItem.allCases.count,
                    "In-memory configuration did not remove duplicates and append missing main items")
        try require(repaired.sideItems.first == .refresh && repaired.sideItems.count == CaptureSideToolbarItem.allCases.count,
                    "In-memory configuration did not append missing side items")

        var custom = CaptureToolbarConfiguration(mainItems: [.copy, .shape, .select], sideItems: [.translate, .refresh, .radius, .ocr])
        custom.hiddenMainItems = Set(CaptureMainToolbarItem.allCases).subtracting([.copy, .shape, .select])
        custom.hiddenSideItems = [.ocr]
        try require(custom.visibleMainItems == [.copy, .shape, .select] && CaptureChromeLayout.toolbarSize(configuration: custom).width == 178,
                    "Main toolbar does not shrink to its reordered visible contents")
        try require(CaptureChromeLayout.sideSize(configuration: custom) == CGSize(width: 42, height: 128),
                    "Side toolbar keeps blank rows for hidden items")
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var configurationsChecked = 0
        for x: CGFloat in [20, 650, 1340] {
            for y: CGFloat in [20, 400, 820] {
                let selection = CGRect(x: x, y: y, width: 60, height: 40)
                let frames = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, configuration: custom)
                let area = bounds.insetBy(dx: 8, dy: 8)
                let expectedCenter = CaptureChromeLayout.radiusButtonCenterY(side: frames.side, radiusIndex: 2, itemCount: 3)
                try require(abs(frames.radius.midY - expectedCenter) < 0.01, "Reordered radius slider is not centered on its actual source button")
                let rectangles = [frames.toolbar, frames.options, frames.side, frames.radius]
                try require(rectangles.allSatisfy { area.contains($0) }, "Customized toolbars escaped the screen")
                for a in 0..<rectangles.count { for b in (a + 1)..<rectangles.count {
                    try require(!rectangles[a].intersects(rectangles[b]), "Customized toolbar controls overlap")
                } }
                configurationsChecked += 1
            }
        }
        let selection = CGRect(x: 400, y: 200, width: 400, height: 300)
        let sideOnly = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, showsMain: false, configuration: custom)
        try require(sideOnly.toolbar.isEmpty && sideOnly.options.isEmpty && !sideOnly.side.isEmpty, "Hiding the main toolbar hid the independent side toolbar")
        custom.hiddenSideItems.insert(.radius)
        let withoutRadius = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, configuration: custom)
        try require(withoutRadius.radius.isEmpty && withoutRadius.side.height == 90, "Hidden radius button still reserves its panel or a blank side row")
        custom.hiddenSideItems = Set(CaptureSideToolbarItem.allCases)
        let mainOnly = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, configuration: custom)
        try require(mainOnly.side.isEmpty && mainOnly.radius.isEmpty && !mainOnly.toolbar.isEmpty, "An empty side toolbar still blocks the main row")
        custom.hiddenMainItems = Set(CaptureMainToolbarItem.allCases)
        try require(CaptureChromeLayout.toolbarSize(configuration: custom).width == 66,
                    "Hiding all main items removed the fixed drag handle or More menu")
        let hidden = CaptureChromeLayout.arrange(selection: selection, bounds: bounds, manualOrigin: nil, showsSide: false, showsMain: false, configuration: custom)
        try require([hidden.toolbar, hidden.options, hidden.side, hidden.radius].allSatisfy(\.isEmpty), "Hidden toolbar hosts reserve transparent canvas space")
        return ["legacyDefaults": "passed", "mediaVisibleByDefault": "passed", "mediaHideAndReorderPersist": "passed",
                "colorPickerVisibilityOrderAndWidth": "passed", "colorPickerLegacyPlacement": "passed",
                "unknownItemsAndDuplicates": "passed", "roundTripPreservesHiddenOrder": "passed",
                "dynamicSizes": "passed", "reorderedRadiusAnchors": configurationsChecked, "independentVisibility": "passed"]
    }
    private static func check(_ frames: CaptureChromeLayout.Frames, in bounds: CGRect) throws {
        let area = bounds.insetBy(dx:8,dy:8)
        let rectangles = [frames.toolbar,frames.options,frames.side,frames.radius]
        try require(rectangles.allSatisfy { area.contains($0) }, "Joint toolbar arrangement escaped a display")
        try require(abs(frames.radius.midY - (frames.side.minY + 26)) < 0.01,
                    "Avoiding the other rows moved the radius slider off its source button center")
        for a in 0..<rectangles.count { for b in (a+1)..<rectangles.count {
            let first = rectangles[a], second = rectangles[b]
            let separated = first.maxX + 6 <= second.minX || second.maxX + 6 <= first.minX ||
                first.maxY + 6 <= second.minY || second.maxY + 6 <= first.minY
            try require(separated, "Joint toolbar arrangement overlaps or loses its six-point gap")
        } }
    }
    private static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "self-check.capture-chrome", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
