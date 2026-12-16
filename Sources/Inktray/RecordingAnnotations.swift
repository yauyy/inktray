import AppKit
import CoreImage

/// One rasterized mark in encoded pixel coordinates, measured from the top left.
struct RecordingAnnotationLayer: Sendable {
    let image: CGImage
    let rect: CGRect
    let effect: ObscureStyle?
    let intensity: CGFloat

    @MainActor static func make(from mark: ImageMark, base: CGImage, outputSize: CGSize) throws -> Self? {
        let xScale = outputSize.width / CGFloat(base.width)
        let yScale = outputSize.height / CGFloat(base.height)
        let mask = mark.tool == .mosaic ? ImageRenderer.obscurePath(mark) : nil
        let bounds = mask?.boundingBoxOfPath ?? ImageRenderer.paintedBounds(mark)
        guard !bounds.isEmpty else { return nil }
        let rect = bounds
            .applying(CGAffineTransform(scaleX: xScale, y: yScale))
            .integral.intersection(CGRect(origin: .zero, size: outputSize))
        guard !rect.isEmpty else { return nil }
        guard let context = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw RecordingFailure("无法渲染录制标注，已停止并保留已录的内容。")
        }
        context.translateBy(x: -rect.minX, y: rect.maxY)
        context.scaleBy(x: xScale, y: -yScale)
        let effect: ObscureStyle?
        if let mask {
            effect = mark.obscureStyle == .solid ? nil : mark.obscureStyle
            context.setFillColor(effect == nil ? mark.color.cgColor : CGColor(gray: 0, alpha: 1))
            context.addPath(mask); context.fillPath()
        } else {
            effect = nil
            ImageRenderer.draw(mark, in: context, base: base)
        }
        guard let image = context.makeImage() else { throw RecordingFailure("无法生成录制标注。") }
        let strength = min(100, max(1, mark.strength))
        let intensity = (effect == .blur ? 1 + strength * 0.30 : 3 + strength * 0.45) * xScale
        return Self(image: image, rect: rect, effect: effect, intensity: intensity)
    }
}

struct RecordingAnnotationSnapshot: Sendable {
    let revision: Int
    let layers: [RecordingAnnotationLayer]

    func composite(over frame: CIImage, preview: ((Int, CIImage, CGRect) -> Void)? = nil) -> CIImage {
        var result = frame
        for (index, layer) in layers.enumerated() {
            let rect = CGRect(x: layer.rect.minX, y: frame.extent.maxY - layer.rect.maxY,
                              width: layer.rect.width, height: layer.rect.height)
            var patch = CIImage(cgImage: layer.image).transformed(by: .init(translationX: rect.minX, y: rect.minY))
            if let effect = layer.effect {
                // Sample this frame after the earlier marks, preserving the
                // stacking order of overlapping blur, mosaic and other marks.
                let pixels = result.cropped(to: rect).clampedToExtent()
                let filtered: CIImage
                if effect == .blur {
                    filtered = pixels.applyingGaussianBlur(sigma: max(0.5, layer.intensity))
                } else {
                    filtered = pixels.applyingFilter("CIPixellate", parameters: [
                        kCIInputScaleKey: max(1, layer.intensity),
                        kCIInputCenterKey: CIVector(x: rect.midX, y: rect.midY)
                    ])
                }
                let transparent = CIImage(color: .clear).cropped(to: rect)
                patch = filtered.cropped(to: rect).applyingFilter("CIBlendWithAlphaMask", parameters: [
                    kCIInputBackgroundImageKey: transparent, kCIInputMaskImageKey: patch
                ]).cropped(to: rect)
                preview?(index, patch, rect)
            }
            result = patch.composited(over: result)
        }
        return result.cropped(to: frame.extent)
    }
}

struct RecordingAnnotationPreview: Sendable {
    let revision: Int
    let effects: [Int: CGImage]
}
