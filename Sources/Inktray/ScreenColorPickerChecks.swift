import AppKit

/// Uses injected selections and no screen sampling interface.
@MainActor enum ScreenColorPickerChecks {
    static func run(directory: URL) throws -> [String: String] {
        let color = NSColor(srgbRed: 0.5, green: 18.0 / 255, blue: 1, alpha: 0.4)
        try require(ScreenColorPicker.hex(color) == "#8012FF", "The sampled RGB color was not rounded to six uppercase HEX digits")
        let extended = NSColor(colorSpace: .extendedSRGB, components: [-0.3, 1.4, 0.5, 1], count: 4)
        try require(ScreenColorPicker.hex(extended) == "#00FF80", "Out-of-range components were not clipped to sRGB")
        try require(ScreenColorPicker.hex(NSColor(white: 0, alpha: 1)) == "#000000", "A grayscale color did not convert to sRGB")

        var handlers: [ScreenColorPicker.SelectionHandler] = []
        weak var retainedSampler: NSColorSampler?
        let picker = ScreenColorPicker { sampler, handler in
            retainedSampler = sampler
            handlers.append(handler)
        }
        var results: [NSColor?] = []
        let result: ScreenColorPicker.SelectionHandler = { results.append($0) }

        try require(picker.pick(result) && picker.isSampling && retainedSampler != nil, "The picker did not start and retain its session")
        try require(!picker.pick(result) && handlers.count == 1, "A second request started while sampling")
        handlers[0](nil)
        try require(!picker.isSampling && retainedSampler == nil && results.count == 1 && results[0] == nil,
                    "Cancellation did not release the session and return nil")

        try require(picker.pick(result) && picker.isSampling && handlers.count == 2, "The picker could not restart after cancellation")
        handlers[0](color)
        try require(picker.isSampling && results.count == 1, "An old callback interfered with the new session")
        handlers[1](color)
        try require(!picker.isSampling && retainedSampler == nil && results.count == 2 &&
                    (results[1].flatMap(ScreenColorPicker.hex) == "#8012FF"),
                    "The selected color was not delivered or its session stayed active")

        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        try require(clipboard.setString("existing clipboard", forType: .string), "Cannot seed the test pasteboard")
        let model = AppModel(storeDirectory: directory, textPasteboard: clipboard, screenColorPicker: picker)
        var feedback: [String] = []
        var windowOpens = 0
        model.onTransientFeedback = { if let message = $0 { feedback.append(message) } }
        model.showWindow = { windowOpens += 1 }
        model.onNavigate = { windowOpens += 1 }

        model.isCapturing = true
        model.pickScreenColor()
        try require(!model.canPickScreenColor && handlers.count == 2, "A picker started during capture")
        model.isCapturing = false
        model.pickScreenColor()
        try require(!model.canPickScreenColor && handlers.count == 3, "The model did not open the picker")
        model.captureRegion()
        try require(!model.isCapturing, "Capture started while the picker was active")
        handlers[2](nil)
        try require(clipboard.string(forType: .string) == "existing clipboard" && feedback.isEmpty,
                    "Cancellation unexpectedly changed the clipboard or showed feedback")

        model.pickScreenColor()
        try require(handlers.count == 4, "The model could not reopen the picker")
        handlers[3](color)
        try require(clipboard.string(forType: .string) == "#8012FF" && feedback == ["已复制 #8012FF"] && windowOpens == 0,
                    "Selection did not copy and confirm the HEX value in the background")

        return ["sRGBHexRoundingAndClamping": "passed", "oneNativeSessionAtATime": "passed",
                "cancellationPreservesClipboard": "passed", "staleCallbacksIgnored": "passed",
                "selectionCopiesWithoutOpeningWindow": "passed", "captureAndPickerDoNotOverlap": "passed"]
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "self-check.screen-color-picker", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
