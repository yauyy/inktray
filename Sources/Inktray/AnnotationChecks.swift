import AppKit

/// Generated images only: no screen capture, model service, user settings or clipboard.
@MainActor enum AnnotationChecks {
    static func run(directory: URL) throws -> [String: Any] {
        let output = directory.appendingPathComponent("annotation-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let numberReport = try checkNumbers(output)
        let textReport = try checkText(output)
        let obscureReport = try checkObscuring(output)
        return ["numbers": numberReport, "text": textReport, "obscuring": obscureReport,
                "physicalIMEAndCursorInteraction": "not executed: requires native UI interaction"]
    }

    private static func checkNumbers(_ output: URL) throws -> [String: Any] {
        let background = try image(width: 660, height: 280) { _, _ in (235, 235, 235) }
        let values = [1, 9, 10, 99, 100]
        let red = NSColor(srgbRed: 0.88, green: 0.08, blue: 0.12, alpha: 1)
        let colors = [red, NSColor(srgbRed: 0.05, green: 0.30, blue: 0.85, alpha: 1), .yellow, .black, .white]
        var marks: [ImageMark] = []
        for row in 0..<2 { for index in values.indices {
            var mark = ImageMark(tool: .number, points: [CGPoint(x: 70 + index*128, y: 75 + row*130)], color: row == 0 ? red : colors[index], width: 4, text: String(values[index]))
            mark.numberDiameter = 54; marks.append(mark)
        } }
        let rendered = try render(background, marks)
        for mark in marks {
            let bounds = ImageRenderer.numberBounds(mark)
            let circle = try crop(rendered, bounds.insetBy(dx: 4, dy: 4))
            let fillCount = count(circle, matching: mark.color)
            try require(fillCount > Int(bounds.width*bounds.height*0.35), "Number \(mark.text) has no substantial filled-circle background")
            let foreground: NSColor = mark.color == .white || mark.color == .yellow ? .black : .white
            let center = CGRect(x: bounds.midX-bounds.width*0.34, y: bounds.midY-bounds.height*0.3, width: bounds.width*0.68, height: bounds.height*0.6)
            try require(count(try crop(rendered, center), matching: foreground) > 18, "Number \(mark.text) has no visible contrasting digits")
            let edge = try sample(rendered, x: Int(bounds.minX + bounds.width*0.1), y: Int(bounds.midY))
            try require(close(edge, rgb(mark.color)), "Number \(mark.text) does not have a filled circular edge")
            try require(close(try sample(rendered, x: Int(bounds.minX), y: Int(bounds.minY)), (235,235,235)), "Number background leaked into the bounding-box corner")
        }
        try write(rendered, to: output.appendingPathComponent("number-badges-1-9-10-99-100.png"))
        let document = ImageDocument(image: background)
        document.tool = .number
        var cursor = AnnotationCursor()
        var previousBadge: NSCursor?
        for number in 1...3 {
            let point = CGPoint(x: 70 + number * 50, y: 75)
            cursor.moved(to: point)
            let badge = cursor.cursor(document: document, pending: nil)
            let center = CGPoint(x: badge.image.size.width / 2, y: badge.image.size.height / 2)
            try require(badge !== AnnotationCursor.hiddenNumber && badge !== previousBadge && badge.hotSpot == center,
                        "Hover must show the next number centered at the click point")
            previousBadge = badge
            let mark = document.makeMark(at: point)
            let bounds = ImageRenderer.numberBounds(mark)
            try require(mark.text == String(number) && CGPoint(x: bounds.midX, y: bounds.midY) == point &&
                        cursor.cursor(document: document, pending: mark) === AnnotationCursor.hiddenNumber,
                        "Pressing must show only the current mark at the click point")
            cursor.didPlace(mark, at: point)
            document.append(mark)
            cursor.moved(to: point)
            try require(document.nextNumber == number + 1 && cursor.cursor(document: document, pending: nil) === AnnotationCursor.hiddenNumber,
                        "A stationary drop must leave just the placed number visible")
        }
        document.undo()
        let restoredBadge = cursor.cursor(document: document, pending: nil)
        try require(document.nextNumber == 3 && restoredBadge !== AnnotationCursor.hiddenNumber,
                    "Undo did not restore the numbered cursor")
        document.numberDiameter = 48
        let resizedBadge = cursor.cursor(document: document, pending: nil)
        let placementWidth = ImageRenderer.numberBounds(document.makeMark(at: .zero)).width
        try require(resizedBadge.image.size.width > restoredBadge.image.size.width &&
                    resizedBadge.image.size.width == placementWidth + 4 &&
                    resizedBadge.hotSpot == CGPoint(x: resizedBadge.image.size.width / 2, y: resizedBadge.image.size.height / 2),
                    "Resizing the number must update the preview around the same placement point")
        return ["oneTwoThreeDigitFilledCircles": "passed", "redBlueYellowBlackWhiteContrast": "passed", "circleCornerClipping": "passed",
                "centeredCursorAndSingleMarkAtPlacement": "passed", "centeredCursorFollowsNumberDiameter": "passed"]
    }

    private static func checkText(_ output: URL) throws -> [String: Any] {
        let background = try image(width: 520, height: 220) { _, _ in (255,255,255) }
        var mark = ImageMark(tool: .text, points: [CGPoint(x: 24, y: 20)], color: .black, width: 4, text: "中文原位标注\n第二行可以编辑\nHello OCR")
        mark.fontSize = 28; mark.textBoxWidth = 450
        let document = ImageDocument(image: background); document.append(mark)
        let first = try rendered(document)
        try require(ImageRenderer.textBounds(mark).height > 75, "Multiline Chinese text was measured as a single line")
        for (lower, upper) in [(20,56),(56,92),(92,130)] {
            let line = try crop(first, CGRect(x: 24, y: lower, width: 450, height: upper-lower))
            try require(count(line, matching: .black) > 20, "Multiline text is missing glyphs in a line")
        }
        try write(first, to: output.appendingPathComponent("text-chinese-multiline.png"))
        var edited = mark; edited.text = "已修改文字\n撤销与重做"; edited.fontSize = 36; edited.textBold = true; edited.color = .systemBlue
        document.replace(edited)
        let second = try rendered(document)
        try require(bytes(first) != bytes(second) && document.marks.count == 1 && document.marks[0].id == mark.id, "Replacing a text annotation duplicated it or did not change rendering")
        document.undo()
        try require(bytes(try rendered(document)) == bytes(first), "Undo did not restore the original text and style")
        document.redo()
        try require(bytes(try rendered(document)) == bytes(second), "Redo did not restore the edited text and style")
        try write(second, to: output.appendingPathComponent("text-edited-redo.png"))
        let resizeBackground = try image(width: 520, height: 360) { _, _ in (255,255,255) }
        var wide = ImageMark(tool: .text, points: [CGPoint(x: 24,y: 20)], color: .black, width: 4,
                             text: "自动换行可调整文本框宽度 Adaptive text annotation width")
        wide.fontSize = 26; wide.textBoxWidth = 450
        var narrow = wide; narrow.textBoxWidth = 210
        let wideBounds = ImageRenderer.textBounds(wide), narrowBounds = ImageRenderer.textBounds(narrow)
        try require(wideBounds.width == 450 && narrowBounds.width == 210 && narrowBounds.height > wideBounds.height,
                    "Manual text width is not preserved or does not wrap text into additional lines")
        let narrowImage = try render(resizeBackground, [narrow])
        try require(count(try crop(narrowImage, CGRect(x: 24,y: wideBounds.maxY,width: 210,height: narrowBounds.maxY-wideBounds.maxY)), matching: .black) > 20,
                    "Narrow text box has no rendered glyphs in its additional lines")
        let right = try crop(narrowImage, CGRect(x: 240,y: 0,width: 280,height: 360))
        try require(count(right,matching:.white) == right.width*right.height, "Narrow text rendering escaped its wrapping width")
        var expandedHeight = narrow; expandedHeight.textBoxHeight = narrowBounds.height+100
        try require(ImageRenderer.textBounds(expandedHeight).height == expandedHeight.textBoxHeight,
                    "Manual minimum text-box height was not retained")
        try require(bytes(try render(resizeBackground,[expandedHeight])) == bytes(narrowImage),
                    "Adding blank text-box height changed glyph pixels or position")
        var shortHeight = narrow; shortHeight.textBoxHeight = 10
        try require(ImageRenderer.textBounds(shortHeight).height == narrowBounds.height && bytes(try render(resizeBackground,[shortHeight])) == bytes(narrowImage),
                    "Short requested text height truncated content")
        let autoDocument = ImageDocument(image:resizeBackground); autoDocument.tool = .text
        try require(autoDocument.makeMark(at:.zero).textAutoSize && !wide.textAutoSize,
                    "New text should default to automatic size without changing legacy constructed marks")
        try write(try render(resizeBackground,[wide]),to:output.appendingPathComponent("text-box-wide.png"))
        try write(narrowImage,to:output.appendingPathComponent("text-box-narrow.png"))
        try write(try render(resizeBackground,[expandedHeight]),to:output.appendingPathComponent("text-box-expanded-height.png"))
        return ["chineseMultilinePixels": "passed", "replaceRetainsIdentity": "passed", "undoRedoRestoreExactRenderedPixels": "passed",
                "manualWidthWrapsAndPreservesBox": "passed", "manualHeightKeepsGlyphPixels": "passed", "shortHeightNeverTruncatesText": "passed",
                "newTextDefaultsToAutoSize": "passed"]
    }

    private static func checkObscuring(_ output: URL) throws -> [String: Any] {
        let original = try image(width: 260, height: 210) { x,y in
            if x < 4 && y < 4 { return (255,0,0) }
            if x < 4 && y >= 206 { return (0,0,255) }
            let cell = ((x/5+y/7)%2 == 0) ? 225 : 30
            return (UInt8(cell), UInt8((cell+x/4)%256), UInt8((cell+y/3)%256))
        }
        // CGImage crop coordinates are the same top-left asset coordinates as marks.
        try require(close(try sample(original, x: 1, y: 1), (255,0,0)) && close(try sample(original, x: 1, y: 208), (0,0,255)), "Fixture sampling is vertically inverted")
        try write(original, to: output.appendingPathComponent("obscure-original.png"))
        var results: [String: Any] = [:]
        for shape in ObscureShape.allCases { for style in ObscureStyle.allCases {
            var mark = ImageMark(tool: .mosaic, points: shape == .rectangle ? [CGPoint(x: 40,y: 40), CGPoint(x: 190,y: 150)] : [CGPoint(x: 45,y: 55), CGPoint(x: 110,y: 65), CGPoint(x: 180,y: 135)], color: .black, width: 26)
            mark.obscureShape = shape; mark.obscureStyle = style; mark.strength = 65
            let result = try render(original, [mark])
            try require(bytes(result) != bytes(original), "\(style.rawValue) \(shape.rawValue) did not change any pixels")
            let affected = shape == .rectangle ? CGRect(x: 40,y: 40,width: 150,height: 110) : CGRect(x: 31,y: 41,width: 163,height: 108)
            try unchangedOutside(result, original, affected: affected)
            if shape == .brush {
                try require(close(try sample(result,x:45,y:135), try sample(original,x:45,y:135)), "Brush altered pixels outside its path but inside its bounding box")
            }
            if style == .solid {
                try require(close(try sample(result,x:110,y:65), (0,0,0)), "Solid brush or rectangle did not fully cover its center")
            }
            try write(result, to: output.appendingPathComponent("obscure-\(shape.rawValue)-\(style.rawValue).png"))
            results["\(shape.rawValue)-\(style.rawValue)"] = "passed: affected pixels and preserved outside pixels"
        } }
        var weak = ImageMark(tool: .mosaic, points: [CGPoint(x:40,y:40),CGPoint(x:190,y:150)], color:.black,width:26)
        weak.obscureStyle = .blur; weak.obscureShape = .rectangle; weak.strength = 1
        var strong = weak; strong.strength = 100
        let weakImage = try render(original,[weak]), strongImage = try render(original,[strong])
        let center = CGRect(x:65,y:65,width:100,height:60)
        try require(bytes(weakImage) != bytes(strongImage), "Blur-strength slider produces identical results")
        try require(variance(try crop(strongImage,center)) < variance(try crop(weakImage,center))*0.8, "Stronger blur did not reduce the fixture's local contrast")
        try write(weakImage,to:output.appendingPathComponent("blur-strength-1.png")); try write(strongImage,to:output.appendingPathComponent("blur-strength-100.png"))
        var solid = weak; solid.obscureStyle = .solid
        var mosaic = weak; mosaic.obscureStyle = .mosaic; mosaic.strength = 80
        let masked = try render(original,[solid,mosaic])
        let inner = try crop(masked,CGRect(x:45,y:45,width:140,height:100))
        try require(count(inner,matching:.black) == inner.width*inner.height, "Mosaic restored content beneath a preceding solid mask")
        try write(masked,to:output.appendingPathComponent("solid-then-mosaic.png"))
        // A click is a round brush dab even when no drag event supplies another point.
        var dab = solid; dab.obscureShape = .brush; dab.points = [CGPoint(x:120,y:90),CGPoint(x:120,y:90)]; dab.width = 30
        let dabImage = try render(original,[dab])
        try require(close(try sample(dabImage,x:120,y:90),(0,0,0)), "Single-click brush dab did not cover its center")
        try require(close(try sample(dabImage,x:105,y:75),try sample(original,x:105,y:75)), "Single-click brush dab is square instead of round")
        results["blurStrengthChangesPixelsAndContrast"] = "passed"
        results["solidThenMosaicNeverRestoresSource"] = "passed"
        results["singleClickRoundDab"] = "passed"
        results["topLeftCoordinateSampling"] = "passed"
        return results
    }

    private static func unchangedOutside(_ result: CGImage, _ original: CGImage, affected: CGRect) throws {
        let w = CGFloat(original.width), h = CGFloat(original.height)
        for rect in [CGRect(x:0,y:0,width:w,height:affected.minY), CGRect(x:0,y:affected.maxY,width:w,height:h-affected.maxY), CGRect(x:0,y:affected.minY,width:affected.minX,height:affected.height), CGRect(x:affected.maxX,y:affected.minY,width:w-affected.maxX,height:affected.height)] where !rect.isEmpty {
            try require(bytes(try crop(result,rect)) == bytes(try crop(original,rect)), "Obscuring changed pixels outside its coverage bounds")
        }
    }
    private static func image(width: Int, height: Int, pixel: (Int,Int) -> (UInt8,UInt8,UInt8)) throws -> CGImage {
        var data = [UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width { let color = pixel(x,y), i = (y*width+x)*4; data[i] = color.0; data[i+1] = color.1; data[i+2] = color.2 } }
        guard let provider = CGDataProvider(data: Data(data) as CFData), let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { throw failure("Cannot create annotation fixture") }
        return image
    }
    private static func render(_ image: CGImage, _ marks: [ImageMark]) throws -> CGImage { guard let value = ImageRenderer.render(image:image,marks:marks) else { throw failure("Annotation renderer returned no image") }; return value }
    private static func rendered(_ document: ImageDocument) throws -> CGImage { guard let value = document.flattened() else { throw failure("Document returned no image") }; return value }
    private static func crop(_ image: CGImage, _ rect: CGRect) throws -> CGImage { guard let value = image.cropping(to:rect.integral) else { throw failure("Cannot sample annotation fixture") }; return value }
    private static func bytes(_ image: CGImage) -> Data {
        let context = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setBlendMode(.copy); context.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        return Data(bytes:context.data!,count:image.width*image.height*4)
    }
    private static func sample(_ image: CGImage,x:Int,y:Int) throws -> (UInt8,UInt8,UInt8) { let data = bytes(try crop(image,CGRect(x:x,y:y,width:1,height:1))); return (data[0],data[1],data[2]) }
    private static func rgb(_ color:NSColor) -> (UInt8,UInt8,UInt8) { let c = color.usingColorSpace(.sRGB)!; return (UInt8(max(0,min(255,(c.redComponent*255).rounded()))),UInt8(max(0,min(255,(c.greenComponent*255).rounded()))),UInt8(max(0,min(255,(c.blueComponent*255).rounded())))) }
    private static func close(_ a:(UInt8,UInt8,UInt8),_ b:(UInt8,UInt8,UInt8)) -> Bool { abs(Int(a.0)-Int(b.0)) < 12 && abs(Int(a.1)-Int(b.1)) < 12 && abs(Int(a.2)-Int(b.2)) < 12 }
    private static func count(_ image:CGImage,matching color:NSColor) -> Int { let data = bytes(image), target = rgb(color); var count = 0; for i in stride(from:0,to:data.count,by:4) { if close((data[i],data[i+1],data[i+2]),target) { count += 1 } }; return count }
    private static func variance(_ image:CGImage) -> Double { let data = bytes(image); var sum = 0.0, squares = 0.0; let n = Double(image.width*image.height); for i in stride(from:0,to:data.count,by:4) { let v = Double(data[i])*0.2126+Double(data[i+1])*0.7152+Double(data[i+2])*0.0722; sum += v; squares += v*v }; return squares/n-pow(sum/n,2) }
    private static func write(_ image:CGImage,to url:URL) throws { guard let data = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:]) else { throw failure("Cannot encode annotation fixture") }; try data.write(to:url) }
    private static func require(_ condition:Bool,_ message:String) throws { if !condition { throw failure(message) } }
    private static func failure(_ message:String) -> NSError { NSError(domain:"self-check.annotation",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
}
