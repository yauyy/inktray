import AppKit

/// Isolated settings and live panel checks; no user clipboard or settings are touched.
@MainActor enum PinAppearanceChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        try require(legacy.pinAppearance == PinAppearance(), "Legacy settings did not migrate to the default pin appearance")
        let previousClosePreference = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"confirmBeforeClosingPins":false}"#.utf8))
        try require(!previousClosePreference.confirmBeforeClosingPins && previousClosePreference.confirmBeforeDiscardingRecording,
                    "An ordinary close preference must not turn off unsaved recording protection")
        try checkDefaultBorderPixels()
        var settings = UserSettings()
        settings.pinAppearance.borderEnabled = true
        settings.pinAppearance.borderColor = "#FF8800"
        settings.pinAppearance.borderWidth = 4
        settings.pinAppearance.shadowEnabled = false
        settings.pinAppearance.highlightStyle = .outline
        settings.pinAppearance.highlightColor = "#6633CC"
        settings.pinAppearance.highlightWidth = 3
        let storeDirectory = directory.appendingPathComponent("pin-style-settings", isDirectory: true)
        let settingsStore = try SettingsStore(directory: storeDirectory)
        try settingsStore.save(settings)
        try require(try settingsStore.load().pinAppearance == settings.pinAppearance, "Pin appearance did not persist through SQLite")
        try require(PinAppearance.hex(PinAppearance.color("#6633CC")) == "#6633CC", "Pin color conversion changed the selected color")

        guard let context = CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failure("Cannot create pin appearance fixture") }
        context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        guard let image = context.makeImage() else { throw failure("Cannot create pin appearance image") }
        let pins = PinnedImageStore()
        defer { pins.closeAll() }
        let first = pins.pin(image, at: CGRect(x: 30, y: 30, width: 160, height: 120))
        let second = pins.pin(image, at: CGRect(x: 210, y: 30, width: 160, height: 120))
        let frames = [first.panel.frame, second.panel.frame]
        first.toggleLock(); second.toggleTopmost()
        pins.updateAppearance(settings.pinAppearance)
        try require(first.appearance == settings.pinAppearance && second.appearance == settings.pinAppearance,
                    "Global style changes did not update every existing pin")
        try require(!first.panel.hasShadow && !second.panel.hasShadow, "Shadow setting did not reach existing panels")
        try require([first.panel.frame, second.panel.frame] == frames && first.isLocked && second.panel.level == .normal,
                    "Appearance changes altered pin geometry, lock or topmost state")
        let third = pins.pin(image, at: CGRect(x: 390, y: 30, width: 160, height: 120))
        try require(third.appearance == settings.pinAppearance, "New pins did not inherit saved appearance")
        first.toggleShadow(); first.toggleBorder()
        pins.updateAppearance(settings.pinAppearance)
        try require(first.appearance.shadowEnabled && !first.appearance.borderEnabled && !second.appearance.shadowEnabled && second.appearance.borderEnabled,
                    "Per-pin menu changes affected another pin")
        var settingsOpened = 0
        var settingsScreen: NSScreen?
        pins.onOpenSettings = { screen in
            settingsOpened += 1
            settingsScreen = screen
        }
        first.openAppearanceSettings()
        try require(settingsOpened == 1, "Pin appearance menu did not open its settings entry")
        try require(settingsScreen?.frame == first.panel.screen?.frame, "Pin appearance settings did not receive the pin's screen")
        try require(first.makeMenu().items.contains(where: { $0.title == "贴图外观" && $0.submenu != nil }), "Pin style submenu is missing")
        var invalid = settings.pinAppearance
        invalid.borderWidth = -.infinity; invalid.highlightWidth = 999
        first.applyAppearance(invalid)
        try require(first.appearance.borderWidth == 1 && first.appearance.highlightWidth == 6, "Invalid style widths were not bounded")
        return [
            "legacySettingsDefaultAppearance": "passed",
            "defaultBorderUsesOneBackingPixel": "passed at 1× and 2×",
            "sqliteAppearanceRoundTrip": "passed",
            "customColorRoundTrip": "passed",
            "allExistingAndNewPinsUseSettings": "passed",
            "appearancePreservesGeometryLockAndLevel": "passed",
            "perPinStyleDoesNotChangeOtherPins": "passed",
            "contextMenuSettingsCallback": "passed",
            "boundedStrokeWidths": "passed",
            "physicalFocusAndColorPicker": "not executed: requires native UI interaction"
        ]
    }

    private static func checkDefaultBorderPixels() throws {
        var appearance = PinAppearance()
        try require(appearance.highlightStyle == .outline, "The default selected pin must use an outline")
        for scale in [1, 2] {
            let pixelWidth = 16 * scale
            let expectedEdges = [0, pixelWidth - 1]
            let inactive = try borderPixels(appearance, scale: scale, selected: false)
            let selected = try borderPixels(appearance, scale: scale, selected: true)
            try require(inactive.isEmpty && selected == expectedEdges, "Selected pin outline did not use one backing pixel")

            appearance.borderEnabled = true
            let regular = try borderPixels(appearance, scale: scale, selected: false)
            try require(regular == expectedEdges, "Regular pin border did not use one backing pixel")
            appearance.borderEnabled = false
        }
    }

    private static func borderPixels(_ appearance: PinAppearance, scale: Int, selected: Bool) throws -> [Int] {
        let pixels = 16 * scale
        var bytes = [UInt8](repeating: 255, count: pixels * pixels * 4)
        try bytes.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: pixels, height: pixels, bitsPerComponent: 8,
                                          bytesPerRow: pixels * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw failure("Cannot create pin outline bitmap")
            }
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            appearance.drawBorder(in: context, bounds: CGRect(x: 0, y: 0, width: 16, height: 16),
                                  scale: CGFloat(scale), selected: selected, includeRegularBorder: true)
        }
        let rowStart = (pixels / 2) * pixels * 4
        return (0..<pixels).filter { bytes[rowStart + $0 * 4] != 255 }
    }

    private static func require(_ value: Bool, _ message: String) throws { if !value { throw failure(message) } }
    private static func failure(_ message: String) -> NSError { NSError(domain: "self-check.pin-appearance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
