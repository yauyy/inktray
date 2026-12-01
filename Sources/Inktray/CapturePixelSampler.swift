import AppKit

/// Reads the frozen capture in raster coordinates with a top-left origin.
@MainActor struct CapturePixelSampler {
    private let image: CGImage
    private let context: CGContext?

    init(image: CGImage) {
        self.image = image
        context = CGColorSpace(name: CGColorSpace.sRGB).flatMap { space in
            CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                          CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        context?.interpolationQuality = .none
        context?.setBlendMode(.copy)
    }

    func color(atPixelX x: Int, y: Int) -> NSColor? {
        guard x >= 0, x < image.width, y >= 0, y < image.height,
              let context, let data = context.data,
              let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }

        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let channels = data.assumingMemoryBound(to: UInt8.self)
        let alpha = CGFloat(channels[3])
        guard alpha > 0 else { return nil }

        return NSColor(srgbRed: min(1, CGFloat(channels[0]) / alpha),
                       green: min(1, CGFloat(channels[1]) / alpha),
                       blue: min(1, CGFloat(channels[2]) / alpha), alpha: alpha / 255)
    }
}
