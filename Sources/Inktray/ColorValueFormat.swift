import AppKit

enum ColorValueFormat: String, CaseIterable, Codable, Identifiable {
    case hex, rgb, hsl

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }

    func string(for color: NSColor) -> String? {
        guard let color = color.usingColorSpace(.sRGB), color.redComponent.isFinite,
              color.greenComponent.isFinite, color.blueComponent.isFinite else { return nil }
        let red = Double(min(1, max(0, color.redComponent)))
        let green = Double(min(1, max(0, color.greenComponent)))
        let blue = Double(min(1, max(0, color.blueComponent)))

        switch self {
        case .hex, .rgb:
            let redByte = Int((red * 255).rounded())
            let greenByte = Int((green * 255).rounded())
            let blueByte = Int((blue * 255).rounded())
            if self == .hex {
                return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
            }
            return "rgb(\(redByte), \(greenByte), \(blueByte))"
        case .hsl:
            return hsl(red: red, green: green, blue: blue)
        }
    }

    private func hsl(red: Double, green: Double, blue: Double) -> String {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let chroma = maximum - minimum
        let lightness = (maximum + minimum) / 2
        let decimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
            .locale(Locale(identifier: "en_US_POSIX"))
        let lightnessPercent = (lightness * 100).formatted(decimal)
        guard chroma > 0 else { return "hsl(0, 0%, \(lightnessPercent)%)" }

        let hueSector: Double
        switch maximum {
        case red: hueSector = (green - blue) / chroma
        case green: hueSector = (blue - red) / chroma + 2
        default: hueSector = (red - green) / chroma + 4
        }
        let hue = (hueSector * 60 + 360).truncatingRemainder(dividingBy: 360)
        let roundedHue = (hue * 100).rounded() / 100
        let hueText = (roundedHue == 360 ? 0 : roundedHue).formatted(decimal)
        let saturation = chroma / (lightness <= 0.5 ? maximum + minimum : 2 - maximum - minimum)
        let saturationPercent = (saturation * 100).formatted(decimal)
        return "hsl(\(hueText), \(saturationPercent)%, \(lightnessPercent)%)"
    }
}
