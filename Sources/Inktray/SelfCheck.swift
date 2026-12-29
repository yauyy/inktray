import AppKit
import SwiftUI
import Vision
import Carbon

/// Uses generated fixtures only. Does not capture the user's screen or call a model server.
@MainActor enum SelfCheck {
    private static func render(_ view: NSView,size: CGSize,to url: URL) {
        view.frame = CGRect(origin:.zero,size:size)
        let window = NSWindow(contentRect:view.frame,styleMask:[.titled],backing:.buffered,defer:false); window.contentView = view
        view.layoutSubtreeIfNeeded()
        if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) { view.cacheDisplay(in:view.bounds,to:bitmap); if let data = bitmap.representation(using:.png,properties:[:]) { try? data.write(to:url) } }
    }
    static func run() {
        let args = CommandLine.arguments
        let path = args.firstIndex(of: "--output").flatMap { $0+1<args.count ? args[$0+1] : nil } ?? NSTemporaryDirectory()+"inktray-self-check"
        let directory = URL(fileURLWithPath:path,isDirectory:true)
        do {
            try FileManager.default.createDirectory(at: directory,withIntermediateDirectories:true)
            let c = CGContext(data:nil,width:960,height:600,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(NSColor.white.cgColor);c.fill(CGRect(x:0,y:0,width:960,height:600))
            NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current = NSGraphicsContext(cgContext:c,flipped:false)
            ("INKTRAY TEST 4827" as NSString).draw(at:CGPoint(x:60,y:430),withAttributes:[.font:NSFont.systemFont(ofSize:58,weight:.semibold),.foregroundColor:NSColor.black])
            ("Screenshot to text" as NSString).draw(at:CGPoint(x:60,y:335),withAttributes:[.font:NSFont.systemFont(ofSize:40),.foregroundColor:NSColor.darkGray])
            NSGraphicsContext.restoreGraphicsState()
            let original = c.makeImage()!
            let doc = ImageDocument(image:original)
            doc.append(ImageMark(tool:.redact,points:[CGPoint(x:40,y:95),CGPoint(x:860,y:200)],color:.black,width:5))
            let flat = doc.flattened()!
            let fixture = NSBitmapImageRep(cgImage:flat).representation(using:.png,properties:[:])!
            try fixture.write(to:directory.appendingPathComponent("redacted-fixture.png"))
            let maskedRequest = VNRecognizeTextRequest(); maskedRequest.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage:flat).perform([maskedRequest])
            let maskedText = (maskedRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n")
            guard !maskedText.contains("4827") else { throw NSError(domain:"self-check",code:2,userInfo:[NSLocalizedDescriptionKey:"Redaction did not cover the expected source pixels"]) }
            doc.append(ImageMark(tool:.mosaic,points:[CGPoint(x:40,y:95),CGPoint(x:860,y:200)],color:.black,width:5))
            let mosaicRequest = VNRecognizeTextRequest(); mosaicRequest.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage:doc.flattened()!).perform([mosaicRequest])
            let mosaicText = (mosaicRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n")
            guard !mosaicText.contains("4827") else { throw NSError(domain:"self-check",code:3,userInfo:[NSLocalizedDescriptionKey:"Mosaic unexpectedly revealed content beneath redaction"]) }
            doc.undo(); doc.undo(); let restored = doc.flattened()!
            let request = VNRecognizeTextRequest();request.recognitionLevel = .accurate;request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage:restored).perform([request])
            let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:"\n")
            guard recognized.contains("4827") else { throw NSError(domain:"self-check",code:1,userInfo:[NSLocalizedDescriptionKey:"OCR fixture mismatch: \(recognized)"]) }
            let isolatedStore = try SettingsStore(directory:directory.appendingPathComponent("database"))
            var settings = UserSettings(); settings.translation.model = "fixture-model"
            try isolatedStore.save(settings)
            guard try isolatedStore.load().translation.model == "fixture-model" else { throw StoreError.database }
            let legacy = Data("{\"ocr\":{\"mode\":\"systemOCR\",\"baseURL\":\"http://127.0.0.1:1234/v1\",\"model\":\"\",\"instruction\":\"\"},\"translation\":{\"mode\":\"localService\",\"baseURL\":\"http://127.0.0.1:1234/v1\",\"model\":\"preserved-model\",\"instruction\":\"\"},\"localOnly\":true}".utf8)
            let migrated = try JSONDecoder().decode(UserSettings.self,from:legacy)
            guard migrated.translation.mode == .localService, migrated.translation.model == "preserved-model", migrated.shortcuts == ShortcutBinding.defaults,
                  migrated.captureMainToolbar, migrated.captureSideToolbar,
                  migrated.scrollCaptureAxis == .vertical, !migrated.scrollCaptureAutomaticCrop,
                  migrated.captureToolbar == CaptureToolbarConfiguration() else { throw StoreError.database }
            // An unknown enum value in one field must fall back for that field only without resetting other settings.
            let partialUnknown = Data("{\"ocr\":{\"mode\":\"futureMode\",\"baseURL\":\"http://127.0.0.1:1234/v1\",\"model\":\"x\",\"instruction\":\"\"},\"translation\":{\"mode\":\"localService\",\"baseURL\":\"http://127.0.0.1:1234/v1\",\"model\":\"kept-model\",\"instruction\":\"\"},\"scrollCaptureAxis\":\"diagonal\",\"copyClosesCapture\":false}".utf8)
            let resilient = try JSONDecoder().decode(UserSettings.self, from: partialUnknown)
            guard resilient.ocr == .ocr, resilient.translation.model == "kept-model", resilient.scrollCaptureAxis == .vertical, !resilient.copyClosesCapture else {
                throw StoreError.database
            }
            settings.captureMainToolbar = false
            settings.captureSideToolbar = false
            settings.scrollCaptureAxis = .horizontal
            settings.scrollCaptureAutomaticCrop = true
            settings.captureToolbar.mainItems = [.copy] + CaptureMainToolbarItem.allCases.filter { $0 != .copy }
            settings.captureToolbar.hiddenMainItems = [.pen, .undo]
            try isolatedStore.save(settings)
            let customized = try isolatedStore.load()
            guard !customized.captureMainToolbar, !customized.captureSideToolbar,
                  customized.scrollCaptureAxis == .horizontal, customized.scrollCaptureAutomaticCrop,
                  customized.captureToolbar == settings.captureToolbar else { throw StoreError.database }
            let combination = ShortcutBinding(keyCode:UInt32(kVK_F18),modifiers:UInt32(cmdKey|controlKey|optionKey),key:"F18")
            let colorShortcut = ShortcutAction.screenColor.rawValue
            var duplicateRejected = false
            do { try ShortcutBinding.validate(["capture":combination,colorShortcut:combination]) } catch { duplicateRejected = true }
            guard duplicateRejected else { throw StoreError.database }
            let shortcutManager = GlobalShortcuts(); shortcutManager.install()
            defer { shortcutManager.stop() }
            try shortcutManager.apply([colorShortcut:combination])
            let blocker = GlobalShortcuts(); blocker.install(); defer { blocker.stop() }
            let occupied = ShortcutBinding(keyCode:UInt32(kVK_F19),modifiers:UInt32(cmdKey|controlKey|optionKey),key:"F19")
            try blocker.apply(["capture":occupied])
            var conflictRejected = false
            do { try shortcutManager.apply([colorShortcut:occupied]) } catch { conflictRejected = true }
            guard conflictRejected, shortcutManager.bindings[colorShortcut] == combination, shortcutManager.registeredCount == 1 else { throw StoreError.database }
            shortcutManager.suspend(true); guard shortcutManager.registeredCount == 0 else { throw StoreError.database }; shortcutManager.suspend(false)
            guard shortcutManager.registeredCount == 1 else { throw StoreError.database }
            let clearKey = ShortcutAction.clearRecordingAnnotations.rawValue
            let oldSettings = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"shortcuts":{}}"#.utf8))
            guard oldSettings.shortcuts == [clearKey: .recordingClear] else { throw StoreError.database }
            let oldConflict = try JSONEncoder().encode(["shortcuts": ["capture": ShortcutBinding.recordingClear]])
            guard try JSONDecoder().decode(UserSettings.self, from: oldConflict).shortcuts[clearKey] == nil else {
                throw StoreError.database
            }
            settings.shortcuts[clearKey] = nil
            try isolatedStore.save(settings)
            guard try isolatedStore.load().shortcuts[clearKey] == nil else { throw StoreError.database }
            conflictRejected = false
            do { try shortcutManager.apply([clearKey: occupied], checking: .clearRecordingAnnotations) }
            catch { conflictRejected = true }
            guard conflictRejected, shortcutManager.registeredCount == 1 else { throw StoreError.database }
            try shortcutManager.apply([clearKey: combination], checking: .clearRecordingAnnotations)
            guard shortcutManager.registeredCount == 0 else { throw StoreError.database }
            shortcutManager.setRecordingActive(true)
            guard shortcutManager.recordingClearBinding == combination else { throw StoreError.database }
            shortcutManager.suspend(true)
            guard shortcutManager.registeredCount == 0 else { throw StoreError.database }
            shortcutManager.suspend(false)
            guard shortcutManager.recordingClearBinding == combination else { throw StoreError.database }
            shortcutManager.setRecordingActive(false)
            guard shortcutManager.registeredCount == 0 else { throw StoreError.database }
            // Best-effort registration at launch must keep non-conflicting shortcuts active even if one is occupied.
            let partialFailures = shortcutManager.applyBestEffort(["capture": occupied, colorShortcut: combination])
            guard partialFailures.count == 1, shortcutManager.registeredCount == 1 else { throw StoreError.database }
            let model = AppModel(storeDirectory:directory.appendingPathComponent("ui-database")); model.setImage(restored); model.page = .home
            render(NSHostingView(rootView:TranslationView(model:model)),size:CGSize(width:740,height:440),to:directory.appendingPathComponent("translation.png"))
            model.settingsSection = .shortcuts
            render(NSHostingView(rootView:PreferencesView(model:model)),size:CGSize(width:920,height:650),to:directory.appendingPathComponent("shortcuts.png"))
            model.settingsSection = .translation
            render(NSHostingView(rootView:PreferencesView(model:model)),size:CGSize(width:920,height:650),to:directory.appendingPathComponent("engine-settings.png"))
            model.settingsSection = .appearance
            render(NSHostingView(rootView:PreferencesView(model:model)),size:CGSize(width:920,height:680),to:directory.appendingPathComponent("appearance-settings.png"))
            model.settingsSection = .capture
            render(NSHostingView(rootView:PreferencesView(model:model)),size:CGSize(width:920,height:680),to:directory.appendingPathComponent("capture-settings.png"))
            render(NSHostingView(rootView:EditorView(model:model,document:doc)),size:CGSize(width:1120,height:730),to:directory.appendingPathComponent("editor.png"))
            doc.tool = .rectangle
            render(NSHostingView(rootView:CaptureToolbarView(document:doc,onAction:{ _ in },onCancel:{})),size:CaptureChromeLayout.toolbarSize,to:directory.appendingPathComponent("capture-toolbar.png"))
            // Every options row must fit inside the width the layout reserves for it.
            let optionsDoc = ImageDocument(image:original)
            for tool in MarkTool.allCases where tool != .select && tool != .crop {
                for shape in ObscureShape.allCases { for style in ObscureStyle.allCases {
                    optionsDoc.tool = tool; optionsDoc.obscureShape = shape; optionsDoc.obscureStyle = style
                    let width = NSHostingView(rootView:AnnotationOptions(document:optionsDoc).fixedSize()).fittingSize.width
                    guard width <= CaptureChromeLayout.optionsSize.width else {
                        throw NSError(domain:"self-check",code:10,userInfo:[NSLocalizedDescriptionKey:"Options for \(tool) \(shape) \(style) are \(width) pt, wider than the reserved \(CaptureChromeLayout.optionsSize.width)"])
                    }
                } }
            }
            // The reserved toolbar width must match its content: no blank side margins.
            let naturalToolbar = NSHostingView(rootView:CaptureToolbarView(document:doc,onAction:{ _ in },onCancel:{}).fixedSize()).fittingSize
            guard naturalToolbar.width <= CaptureChromeLayout.toolbarSize.width + 0.5, CaptureChromeLayout.toolbarSize.width - naturalToolbar.width <= 2 else {
                throw NSError(domain:"self-check",code:9,userInfo:[NSLocalizedDescriptionKey:"Toolbar width \(CaptureChromeLayout.toolbarSize.width) does not match its content \(naturalToolbar.width)"])
            }
            for (tool, filename) in [(MarkTool.text, "text-options.png"), (.pen, "stroke-options.png"), (.mosaic, "mosaic-options.png")] {
                doc.tool = tool
                render(NSHostingView(rootView:AnnotationOptions(document:doc)),size:CaptureChromeLayout.optionsSize,to:directory.appendingPathComponent(filename))
            }
            let radiusPresentation = CapturePresentation(); radiusPresentation.cornerRadius = 32
            render(NSHostingView(rootView:CaptureRadiusOptionsView(presentation:radiusPresentation)),size:CGSize(width:190,height:44),to:directory.appendingPathComponent("radius-options.png"))
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let presentation = CapturePresentation()
                let host = NSHostingView(rootView:CaptureRadiusOptionsView(presentation:presentation))
                host.appearance = NSAppearance(named:appearance)
                render(host,size:CaptureChromeLayout.radiusSize,to:directory.appendingPathComponent("radius-zero-\(name).png"))
            }
            doc.tool = .rectangle
            if let screen = NSScreen.main {
                var previewSettings = UserSettings(); previewSettings.captureMagnifier = false; previewSettings.captureInfo = false
                let selection = SelectionView(image:original, screen:screen, settings:previewSettings)
                selection.selection = CGRect(x:70,y:70,width:450,height:260)
                render(selection,size:CGSize(width:620,height:420),to:directory.appendingPathComponent("capture-selection-handles.png"))
                selection.selection = CGRect(x:260,y:170,width:70,height:46)
                render(selection,size:CGSize(width:620,height:420),to:directory.appendingPathComponent("capture-small-selection-handles.png"))
                selection.updateToolbarSkin(.glass)
                selection.selection = CGRect(x: 35, y: 28, width: 340, height: 150)
                render(selection, size: CGSize(width: 410, height: 206), to: directory.appendingPathComponent("capture-glass-handles.png"))
            }
            model.settingsSection = .pin
            render(NSHostingView(rootView:PreferencesView(model:model)),size:CGSize(width:920,height:680),to:directory.appendingPathComponent("pin-settings.png"))
            let pinReport = try PinChecks.run(directory: directory)
            let longResultReport = try LongCaptureResultChecks.run(directory: directory.appendingPathComponent("long-results"))
            let applicationLifetimeReport = try ApplicationLifetimeChecks.run(directory: directory.appendingPathComponent("application-lifetime"))
            let pinAppearanceReport = try PinAppearanceChecks.run(directory: directory)
            let captureChromeReport = try CaptureChromeChecks.run()
            let captureLifecycleReport = try CaptureLifecycleChecks.run(directory:directory)
            let captureOutputReport = try CaptureReviewChecks.rendering(directory:directory)
            let captureInteractionReport = try CaptureInteractionChecks.run()
            let captureTextSelectionReport = try CaptureTextSelectionChecks.run(directory: directory)
            let captureEscapeReport = try CaptureEscapeChecks.run()
            let captureRenderReport = try CaptureRenderChecks.run()
            let windowDetectionReport = try CaptureWindowDetectionChecks.run(directory: directory)
            let annotationDefaultsReport = try AnnotationDefaultsChecks.run()
            let translationViewReport = try TranslationViewChecks.run(directory: directory)
            let translationHistoryReport = try TranslationHistoryChecks.run(directory: directory)
            let screenColorReport = try ScreenColorPickerChecks.run(directory: directory.appendingPathComponent("screen-color"))
            let capturePixelSamplerReport = try CapturePixelSamplerChecks.run()
            let colorValueFormatReport = try ColorValueFormatChecks.run()
            let ocrAccuracyReport = try SystemOCRChecks.run(directory: directory)
            let annotationReport = try AnnotationChecks.run(directory: directory)
            let annotationGestureReport = try AnnotationGestureChecks.run(directory: directory)
            let shapeResizeReport = try ShapeResizeChecks.run()
            let penConstraintReport = try PenStrokeConstraintChecks.run()
            let recordingAnnotationInteractionReport = try RecordingAnnotationInteractionChecks.run()
            let inlineTextReport = try InlineTextEditorChecks.run(directory: directory)
            var deniedRequests = 0
            let deniedPermission = ScreenCapturePermission(preflight: { false }, request: { deniedRequests += 1; return false })
            for _ in 0..<4 { deniedPermission.requestOnceIfNeeded() }
            var grantedRequests = 0
            let grantedPermission = ScreenCapturePermission(preflight: { true }, request: { grantedRequests += 1; return true })
            for _ in 0..<4 { grantedPermission.requestOnceIfNeeded() }
            var reentrantRequests = 0
            var reentrantPermission: ScreenCapturePermission!
            reentrantPermission = ScreenCapturePermission(preflight: { false }, request: {
                reentrantRequests += 1; reentrantPermission.requestOnceIfNeeded(); return false
            })
            reentrantPermission.requestOnceIfNeeded()
            reentrantPermission = nil
            var developmentPreflights = 0
            var developmentRequests = 0
            let developmentPermission = ScreenCapturePermission(allowsSystemRequest: false,
                preflight: { developmentPreflights += 1; return false },
                request: { developmentRequests += 1; return false })
            for _ in 0..<4 { developmentPermission.requestOnceIfNeeded() }
            guard deniedRequests == 1, grantedRequests == 0, reentrantRequests == 1,
                  developmentPreflights == 0, developmentRequests == 0, !developmentPermission.didRequest,
                  ScreenCapturePermission.isAccessFailure(NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801)),
                  !ScreenCapturePermission.isAccessFailure(NSError(domain: "other", code: -3801)) else { throw StoreError.database }
            let report: [String:Any] = ["systemOCR":"passed","ocrText":recognized,"redactionBeforeOCR":"passed","mosaicAfterRedaction":"passed","sqliteSettingsRoundTrip":"passed","imageRevisionUndo":doc.revision == 4,"screenCapture":"not executed: requires user permission and real interaction","translationAPI":"not executed","legacySettingsMigration":"passed","shortcutDuplicateRejection":"passed","shortcutSystemConflictRollback":"passed","shortcutSuspendResume":"passed","pinnedImages":pinReport,"pinAppearance":pinAppearanceReport,"captureChrome":captureChromeReport,"annotations":annotationReport,"inlineTextEditing":inlineTextReport,"screenCaptureRequestOncePerProcess":"passed: injected preflight/request, not native TCC acceptance","productAcceptance":"not complete"]
            var finalReport = report; finalReport["captureLifecycle"] = captureLifecycleReport
            finalReport["longCaptureResults"] = longResultReport
            finalReport["applicationLifetime"] = applicationLifetimeReport
            finalReport["captureRoundedOutput"] = captureOutputReport
            finalReport["captureInteraction"] = captureInteractionReport
            finalReport["captureTextSelection"] = captureTextSelectionReport
            finalReport["captureEscape"] = captureEscapeReport
            finalReport["annotationGestures"] = annotationGestureReport
            finalReport["shapeResize"] = shapeResizeReport
            finalReport["penStrokeConstraint"] = penConstraintReport
            finalReport["recordingAnnotationInteraction"] = recordingAnnotationInteractionReport
            finalReport["captureRender"] = captureRenderReport
            finalReport["captureWindowDetection"] = windowDetectionReport
            finalReport["annotationDefaults"] = annotationDefaultsReport
            finalReport["translationView"] = translationViewReport
            finalReport["translationHistory"] = translationHistoryReport
            finalReport["screenColor"] = screenColorReport
            finalReport["capturePixelSampler"] = capturePixelSamplerReport
            finalReport["colorValueFormat"] = colorValueFormatReport
            finalReport["systemOCRAccuracy"] = ocrAccuracyReport
            finalReport["developmentScreenCaptureSkipsPermissionRequest"] = "passed: no preflight or request"
            finalReport["toolbarSettingsMigrationAndPersistence"] = "passed: legacy defaults and customized SQLite round trip"
            try JSONSerialization.data(withJSONObject:finalReport,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("report.json"))
            print("Self-check passed: \(directory.path)")
        } catch { fputs("Self-check failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
}
