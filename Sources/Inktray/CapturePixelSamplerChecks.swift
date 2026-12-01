import AppKit

@MainActor enum CapturePixelSamplerChecks {
    static func run() throws -> [String: String] {
        let image = try fixture(width: 2, height: 2, colorSpace: CGColorSpace.sRGB, pixels: [
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 0, 0, 0, 0
        ])
        let sampler = CapturePixelSampler(image: image)
        try require(sampler.color(atPixelX: 0, y: 0).flatMap(ScreenColorPicker.hex) == "#FF0000" &&
                    sampler.color(atPixelX: 1, y: 0).flatMap(ScreenColorPicker.hex) == "#00FF00" &&
                    sampler.color(atPixelX: 0, y: 1).flatMap(ScreenColorPicker.hex) == "#0000FF",
                    "Sampling changed raster orientation or read an adjacent pixel")
        try require(sampler.color(atPixelX: 1, y: 1) == nil &&
                    sampler.color(atPixelX: -1, y: 0) == nil &&
                    sampler.color(atPixelX: 2, y: 0) == nil &&
                    sampler.color(atPixelX: 0, y: 2) == nil,
                    "Transparent or out-of-bounds pixels returned a color")
        try require(sampler.color(atPixelX: 0, y: 0).flatMap(ScreenColorPicker.hex) == "#FF0000",
                    "The prior samples affected the reused bitmap")

        let displayP3 = try fixture(width: 1, height: 1, colorSpace: CGColorSpace.displayP3,
                                    pixels: [200, 90, 40, 255])
        let actual = CapturePixelSampler(image: displayP3).color(atPixelX: 0, y: 0)
        let expected = NSColor(displayP3Red: 200.0 / 255, green: 90.0 / 255, blue: 40.0 / 255, alpha: 1)
            .usingColorSpace(.sRGB)
        let components: [KeyPath<NSColor, CGFloat>] = [\.redComponent, \.greenComponent, \.blueComponent]
        try require(actual.flatMap { result in
            expected.map { reference in
                components.allSatisfy { abs(result[keyPath: $0] - reference[keyPath: $0]) <= 1.0 / 255 }
            }
        } == true && actual.flatMap(ScreenColorPicker.hex) != "#C85A28",
                    "Display P3 was not converted to sRGB")

        return ["topLeftRasterAndAdjacentPixels": "passed", "transparentAndOutOfBounds": "passed",
                "reusedBitmapHasNoStalePixel": "passed", "displayP3ToSRGB": "passed"]
    }

    private static func fixture(width: Int, height: Int, colorSpace: CFString, pixels: [UInt8]) throws -> CGImage {
        guard let space = CGColorSpace(name: colorSpace),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw failure("Could not create the sampling fixture")
        }
        return image
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw failure(message) }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "self-check.capture-pixel-sampler", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
