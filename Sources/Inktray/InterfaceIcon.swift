import AppKit
import SwiftUI

/// A shared optical grid: 24 units, 1.8-unit round stroke, and 18-point controls.
/// No system-symbol font metrics or text glyphs participate in icon layout.
struct InterfaceIcon: View {
    let symbol: String
    var size: CGFloat = 18

    var body: some View {
        let icon = InterfaceIcons.definition(symbol)
        ZStack {
            ForEach(icon.paths.indices, id: \.self) { index in
                let segment = icon.paths[index]
                if segment.fill {
                    InterfaceIconShape(iconPath: Path(segment.path)).fill()
                } else {
                    InterfaceIconShape(iconPath: Path(segment.path))
                        .stroke(style: StrokeStyle(lineWidth: size * InterfaceIcons.strokeWidth / 24,
                                                   lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct InterfaceIconShape: Shape {
    let iconPath: Path
    func path(in rect: CGRect) -> Path {
        var transform = CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24)
        transform.tx = rect.minX; transform.ty = rect.minY
        return iconPath.applying(transform)
    }
}

enum InterfaceIcons {
    struct Segment {
        let path: CGPath
        let fill: Bool
    }
    struct Definition {
        let paths: [Segment]
    }
    private struct Catalog: Decodable {
        let viewBox: Double
        let strokeWidth: Double
        let icons: [String: Entry]
    }
    private struct Entry: Decodable {
        let aliases: [String]
        let paths: [SourcePath]
    }
    private struct SourcePath: Decodable {
        let d: String
        let fill: Bool
    }
    private static let catalog = try! JSONDecoder().decode(Catalog.self, from: Data(InterfaceIconCatalog.json.utf8))
    static let strokeWidth = CGFloat(catalog.strokeWidth)
    private static let definitions: [String: Definition] = {
        var result: [String: Definition] = [:]
        for (name, entry) in catalog.icons {
            let definition = Definition(paths: entry.paths.map { Segment(path: parse($0.d), fill: $0.fill) })
            result[name] = definition
            for alias in entry.aliases { result[alias] = definition }
        }
        return result
    }()

    static var symbols: [String] { definitions.keys.sorted() }
    static func contains(_ symbol: String) -> Bool { definitions[symbol] != nil }
    static func definition(_ symbol: String) -> Definition {
        definitions[symbol] ?? definitions["info"]!
    }

    /// AppKit menus, text handles, and the tray use the exact same vector paths.
    static func image(symbol: String, size: CGFloat = 18, color: NSColor? = nil) -> NSImage {
        render(symbol: symbol, size: size, color: color, solidBackground: false)
    }

    /// A filled template gives the menu-bar brand its own silhouette. The S3
    /// artwork is knocked out of the plate so macOS can tint both appearances.
    static func statusItemImage(size: CGFloat = 18) -> NSImage {
        render(symbol: "inktray.logo", size: size, color: nil, solidBackground: true)
    }

    private static func render(symbol: String, size: CGFloat, color: NSColor?, solidBackground: Bool) -> NSImage {
        let definition = definition(symbol)
        let image = NSImage(size: CGSize(width: size, height: size), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / 24, y: rect.height / 24)
            context.setStrokeColor((color ?? .black).cgColor)
            context.setFillColor((color ?? .black).cgColor)
            context.setLineWidth(strokeWidth)
            context.setLineCap(.round); context.setLineJoin(.round)
            if solidBackground {
                context.addPath(CGPath(roundedRect: CGRect(x: 2, y: 2, width: 20, height: 20),
                                       cornerWidth: 4.5, cornerHeight: 4.5, transform: nil))
                context.fillPath()
                context.setBlendMode(.clear)
            }
            for segment in definition.paths {
                context.addPath(segment.path)
                if segment.fill { context.fillPath() } else { context.strokePath() }
            }
            context.restoreGState()
            return true
        }
        image.isTemplate = color == nil
        return image
    }

    /// The source intentionally uses only absolute M/L/C/Q/Z commands.
    private static func parse(_ source: String) -> CGPath {
        let expression = try! NSRegularExpression(pattern: "[MLCQZ]|-?[0-9]+(?:\\.[0-9]+)?")
        let string = source as NSString
        let tokens = expression.matches(in: source, range: NSRange(location: 0, length: string.length))
            .map { string.substring(with: $0.range) }
        let path = CGMutablePath()
        var index = 0
        func number() -> CGFloat { defer { index += 1 }; return CGFloat(Double(tokens[index])!) }
        func point() -> CGPoint { CGPoint(x: number(), y: number()) }
        while index < tokens.count {
            let command = tokens[index]; index += 1
            switch command {
            case "M": path.move(to: point())
            case "L": path.addLine(to: point())
            case "C":
                let first = point(), second = point(), end = point()
                path.addCurve(to: end, control1: first, control2: second)
            case "Q":
                let control = point(), end = point()
                path.addQuadCurve(to: end, control: control)
            case "Z": path.closeSubpath()
            default: preconditionFailure("Unsupported icon path command: \(command)")
            }
        }
        return path
    }
}
