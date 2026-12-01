import AppKit

enum ColorValueFormatChecks {
    static func run() throws -> [String: String] {
        let color = NSColor(srgbRed: 0.5, green: 18.0 / 255, blue: 1, alpha: 0.4)
        try require(ColorValueFormat.hex.string(for: color) == "#8012FF", "HEX did not round sRGB bytes")
        try require(ColorValueFormat.rgb.string(for: color) == "rgb(128, 18, 255)", "RGB did not round sRGB bytes")
        try require(ColorValueFormat.hsl.string(for: color) == "hsl(267.72, 100%, 53.53%)", "HSL lost decimal precision")

        let extended = NSColor(colorSpace: .extendedSRGB, components: [-0.3, 1.4, 0.5, 1], count: 4)
        try require(ColorValueFormat.rgb.string(for: extended) == "rgb(0, 255, 128)", "RGB did not clip out-of-range components")
        let green = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1)
        try require(ColorValueFormat.hsl.string(for: green) == "hsl(150, 50%, 40%)", "HSL did not use the green hue sector")
        let gray = NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        try require(ColorValueFormat.hsl.string(for: gray) == "hsl(0, 0%, 50%)", "Grayscale HSL did not have zero saturation")
        let almostRed = NSColor(srgbRed: 1, green: 0, blue: 0.000001, alpha: 1)
        try require(ColorValueFormat.hsl.string(for: almostRed) == "hsl(0, 100%, 50%)", "Rounded hue did not wrap to zero")

        let decoder = JSONDecoder()
        for saved in [#"{"appearance":"dark"}"#, #"{"appearance":"dark","colorValueFormat":"cmyk"}"#] {
            let decoded = try decoder.decode(UserSettings.self, from: Data(saved.utf8))
            try require(decoded.colorValueFormat == .hex && decoded.appearance == "dark",
                        "Absent or unknown color formats did not preserve existing settings with the HEX default")
        }
        try require(UserSettings().colorValueFormat == .hex, "New settings did not default to HEX")
        for format in ColorValueFormat.allCases {
            var settings = UserSettings()
            settings.colorValueFormat = format
            let restored = try decoder.decode(UserSettings.self, from: JSONEncoder().encode(settings))
            try require(restored.colorValueFormat == format, "The selected color format did not survive encoding and decoding")
        }

        return ["sRGBColorFormats": "passed", "hslBoundariesAndRounding": "passed", "colorFormatSettingsCompatibility": "passed"]
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "self-check.color-value-format", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
