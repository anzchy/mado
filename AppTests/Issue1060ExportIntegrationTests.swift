import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoMacUI

@MainActor @Suite(.serialized) struct Issue1060ExportIntegrationTests {
    @Test(.timeLimit(.minutes(3))) func issue1060ViewerShortSavedNameRendersEveryGlyph() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 960, height: 640))
        window.makeKeyAndOrderFront(nil)
        let name = "smoke-jpeg-half.jpg"
        controller.showViewerSavedConfirmation(context.folder.appendingPathComponent(name))
        let confirmation = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        let field = confirmation.messageField
        let full = String(format: String(localized: "Saved as %@"), name)
        #expect(field.stringValue == full)
        #expect(confirmation.frame.height == 36)

        func pixels(_ view: NSView) throws -> Data {
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }
        let baseline = try pixels(field)
        #expect(try pixels(field) == baseline, "native bitmap capture must be repeatable")

        let reference = NSTextField(labelWithString: full)
        reference.font = field.font
        reference.textColor = field.textColor
        reference.lineBreakMode = .byClipping
        reference.frame = NSRect(origin: .zero, size: field.bounds.size)
        reference.appearance = field.effectiveAppearance
        context.content.addSubview(reference)
        defer { reference.removeFromSuperview() }
        let unclipped = try pixels(reference)
        #expect(try pixels(reference) == unclipped, "independent native reference must be repeatable")
        reference.stringValue = ""
        let empty = try pixels(reference)
        reference.stringValue = full
        #expect(baseline != empty && unclipped != empty, "both native captures must contain text ink")

        for (fragment, replacement) in [("Saved", "Xaved"), ("smoke", "smoxe"), (".jpg", ".jpe")] {
            let changed = full.replacingOccurrences(of: fragment, with: replacement)
            #expect(changed != full)
            reference.stringValue = changed
            #expect(try pixels(reference) != unclipped, "reference must expose changed glyph: \(fragment)")
            field.stringValue = changed
            #expect(try pixels(field) != baseline, "production must visibly expose changed glyph: \(fragment)")
        }
        field.stringValue = full
        reference.stringValue = full
        #expect(try pixels(field) == unclipped,
                "the actual Viewer confirmation must render the complete short filename")
    }

    @Test(.timeLimit(.minutes(3))) func issue1060IntegrationFileMenuHasViewerOnlyExportWithoutShortcut() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.window?.makeKeyAndOrderFront(nil)
        context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(),
            openWithoutWindow: {}, openSettings: {}, openDiagnostics: {},
            windowController: { controller })
        let item = try context.item("viewer.export.menu")
        #expect(item.title == String(localized: "Export…"))
        #expect(item.keyEquivalent.isEmpty)
        #expect(try context.enabled("viewer.export.menu"))
        controller.showGrid()
        #expect(!(try context.enabled("viewer.export.menu")))
        controller.session.imageLoader.close()
        #expect(!(try context.enabled("viewer.export.menu")))
    }

    @Test(.timeLimit(.minutes(3))) func issue1060IntegrationMenuRejectsModalAndAnnotateMode() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(),
            openWithoutWindow: {}, openSettings: {}, openDiagnostics: {},
            windowController: { controller })
        let foreign = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(foreign, completionHandler: nil)
        #expect(!(try context.enabled("viewer.export.menu")))
        window.endSheet(foreign)
        try await waitUntil("export modal freed") { window.attachedSheet == nil }
        #expect(try context.enabled("viewer.export.menu"))
        #expect(window.makeFirstResponder(controller.canvas))
        controller.enterAnnotateMode()
        context.mark()
        #expect(!(try context.enabled("viewer.export.menu")))
    }

    @Test(.timeLimit(.minutes(3))) func issue1060IntegrationOptionsCancelAllowsRetryWithoutFeedback() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.window?.makeKeyAndOrderFront(nil)
        context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(),
            openWithoutWindow: {}, openSettings: {}, openDiagnostics: {},
            windowController: { controller })
        var results: [ViewerExportFlow.Result] = []
        controller.exportFeedback = { results.append($0) }
        try context.perform("viewer.export.menu")
        try await waitUntil("export options") { controller.activeExportSheet != nil }
        #expect(!(try context.enabled("viewer.export.menu")))
        controller.requestExport()
        controller.activeExportSheet?.cancel()
        try await waitUntil("export cancellation") { controller.canExportFromMenu }
        #expect(results.isEmpty)
        try context.perform("viewer.export.menu")
        try await waitUntil("retry options") { controller.activeExportSheet != nil }
        controller.activeExportSheet?.cancel()
        #expect(results.isEmpty)
        #expect(controller.canExportFromMenu)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerHostShowsSavedFilenameAndOwnsLifecycle() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(controller.canvas))
        let first = context.folder.appendingPathComponent("visible-export.png")
        let second = context.folder.appendingPathComponent("visible-export-again.png")
        var target = first
        let flow = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })
        controller.exportFlowOverride = flow
        controller.requestExport()
        try await waitUntil("first export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("first export written", timeout: .seconds(60)) {
            FileManager.default.fileExists(atPath: first.path) && controller.canExportFromMenu
        }
        guard !context.views(AnnotateSaveConfirmationView.self).isEmpty else {
            Issue.record("the completed Viewer export has no visible confirmation")
            return
        }
        try await waitUntil("visible Viewer save confirmation", timeout: .seconds(60)) {
            context.views(AnnotateSaveConfirmationView.self).first?.messageField.stringValue.contains(first.lastPathComponent) == true
        }
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(!controller.session.isAnnotating)
        #expect(window.firstResponder === controller.canvas)
        #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
        let confirmation = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        let frame = context.topLeft(confirmation)
        #expect(frame.minX >= 0 && frame.maxX <= context.content.bounds.width)
        #expect(frame.minY >= 0 && frame.maxY <= context.content.bounds.height)
        #expect(confirmation.revealButton.isEnabled && confirmation.closeButton.isEnabled)
        let appURL = Bundle(for: ExportOptionsSheet.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("Mado.app")
        let app = try #require(Bundle(url: appURL))
        for (locale, expected) in [("en", "Saved as %@"), ("zh-Hans", "已存储为 %@")] {
            let languageURL = try #require(app.url(forResource: locale, withExtension: "lproj"))
            let languageBundle = try #require(Bundle(url: languageURL))
            let compiled = languageBundle.localizedString(forKey: "Saved as %@", value: nil, table: "Localizable")
            #expect(compiled == expected)
            let shown = String(format: compiled, first.lastPathComponent)
            expectLayoutFits(layoutLabelMeasure(shown,
                font: confirmation.messageField.font ?? .systemFont(ofSize: 12),
                frame: confirmation.messageField.frame.size),
                view: confirmation.messageField, shown: shown, locale: locale,
                test: "issue1060ViewerHostShowsSavedFilenameAndOwnsLifecycle")
        }

        target = second
        controller.requestExport()
        try await waitUntil("second export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("replacement Viewer confirmation", timeout: .seconds(60)) {
            context.views(AnnotateSaveConfirmationView.self).first?.messageField.stringValue.contains(second.lastPathComponent) == true
        }
        #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
        controller.open(context.second)
        try await waitUntil("second source shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerLongFilenameFeedbackFitsAndKeepsActions() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 960, height: 640))
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(controller.canvas))

        let english = String(repeating: "a", count: 196) + ".png"
        let chinese = String(repeating: "长", count: 66) + ".png"
        #expect(english.utf8.count == 200)
        #expect(chinese.utf8.count == 202)
        var target = context.folder.appendingPathComponent(english)
        var revealed: [URL] = []
        controller.annotateRevealInFinder = { revealed.append($0) }
        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })

        func expectContained(_ confirmation: AnnotateSaveConfirmationView) {
            let content = context.content.bounds
            for view in [confirmation, confirmation.messageField, confirmation.revealButton, confirmation.closeButton] {
                let frame = context.topLeft(view)
                #expect(frame.minX >= 0 && frame.maxX <= content.width)
                #expect(frame.minY >= 0 && frame.maxY <= content.height)
            }
            #expect(confirmation.bounds.contains(confirmation.messageField.frame))
            #expect(confirmation.bounds.contains(confirmation.revealButton.frame))
            #expect(confirmation.bounds.contains(confirmation.closeButton.frame))
            #expect(confirmation.revealButton.isEnabled && confirmation.closeButton.isEnabled)
            #expect(!(confirmation.revealButton.accessibilityLabel() ?? "").isEmpty)
            #expect(confirmation.closeButton.accessibilityLabel() == String(localized: "Close"))
        }

        for (name, width) in [(english, CGFloat(960)), (chinese, CGFloat(960))] {
            window.setContentSize(NSSize(width: width, height: 640))
            target = context.folder.appendingPathComponent(name)
            controller.requestExport()
            try await waitUntil("long-name export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
            controller.activeExportSheet?.submit()
            let saved = target
            try await waitUntil("long-name export feedback", timeout: .seconds(60)) {
                FileManager.default.fileExists(atPath: saved.path)
                    && context.views(AnnotateSaveConfirmationView.self).first?.fileName == name
            }
            #expect(try Data(contentsOf: saved).isEmpty == false)
            #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
            let confirmation = try #require(context.views(AnnotateSaveConfirmationView.self).first)
            #expect(confirmation.messageField.accessibilityLabel() == String(format: String(localized: "Saved as %@"), name))
            expectContained(confirmation)
            window.setContentSize(NSSize(width: 640, height: 480))
            expectContained(confirmation)
            let narrowWidth = confirmation.frame.width
            window.setContentSize(NSSize(width: 960, height: 640))
            expectContained(confirmation)
            #expect(confirmation.frame.width > narrowWidth)
            confirmation.revealButton.performClick(nil)
            #expect(revealed.last == saved)
        }
        let confirmation = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        confirmation.closeButton.performClick(nil)
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
        #expect(window.firstResponder === controller.canvas)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerSavedFeedbackFitsProductionMinimum() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 960, height: 640))
        window.makeKeyAndOrderFront(nil)
        let original = try Data(contentsOf: context.first)
        let target = context.folder.appendingPathComponent("minimum-feedback.png")
        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })
        controller.requestExport()
        try await waitUntil("minimum-fit export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("minimum-fit export feedback", timeout: .seconds(60)) {
            FileManager.default.fileExists(atPath: target.path)
                && context.views(AnnotateSaveConfirmationView.self).first?.fileName == target.lastPathComponent
        }
        #expect(try Data(contentsOf: target).isEmpty == false)
        #expect(try Data(contentsOf: context.first) == original)
        let confirmation = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        let fixedControls = confirmation.frame.width - confirmation.messageField.frame.width
        let minimum = window.contentMinSize
        #expect(minimum == NSSize(width: 238, height: 168))
        #expect(minimum.width < fixedControls + 64,
                "the production minimum must exercise the old controls-plus-dock overflow")
        window.setContentSize(minimum)
        #expect(context.content.bounds.size == minimum)
        for view in [confirmation, confirmation.messageField, confirmation.revealButton, confirmation.closeButton] {
            let frame = context.topLeft(view)
            #expect(frame.minX >= 0 && frame.maxX <= minimum.width,
                    "\(type(of: view)) escapes the production minimum: \(frame)")
            #expect(frame.minY >= 0 && frame.maxY <= minimum.height)
        }
        #expect(confirmation.messageField.frame.width > 0,
                "a positive filename glyph region is required at the native minimum")
        #expect(confirmation.revealButton.isEnabled && confirmation.closeButton.isEnabled)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerMinimumWidthSweepAndShortNaturalFit() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 960, height: 640))
        window.makeKeyAndOrderFront(nil)
        let name = "minimum-feedback.png"
        let target = context.folder.appendingPathComponent(name)
        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(name, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })
        controller.requestExport()
        try await waitUntil("width-sweep export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("width-sweep export feedback", timeout: .seconds(60)) {
            FileManager.default.fileExists(atPath: target.path)
                && context.views(AnnotateSaveConfirmationView.self).first?.fileName == name
        }
        let feedback = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        let text = String(format: String(localized: "Saved as %@"), name)
        #expect(feedback.messageField.stringValue == text)
        #expect(feedback.messageField.accessibilityLabel() == text)
        #expect(feedback.messageField.accessibilityHelp() == text)
        #expect(feedback.messageField.toolTip == text)
        let font = try #require(feedback.messageField.font)
        let natural = ceil((text as NSString).size(withAttributes: [.font: font]).width * LayoutFit.margin)
        let fixed = feedback.frame.width - feedback.messageField.frame.width
        let minimum = window.contentMinSize
        #expect(minimum == NSSize(width: 238, height: 168))
        #expect(minimum.width < fixed + 64)
        let naturalTransition = Int(ceil(fixed + natural + 64))
        let originalSource = try Data(contentsOf: context.first)
        for width in Int(minimum.width)...960 {
            window.setContentSize(NSSize(width: CGFloat(width), height: 640))
            let content = context.content.bounds
            #expect(content.width == CGFloat(width))
            for item in [feedback, feedback.tick, feedback.messageField,
                         feedback.revealButton, feedback.closeButton] {
                let rect = context.topLeft(item)
                #expect(rect.minX >= 0 && rect.maxX <= content.width,
                        "width=\(width) item=\(type(of: item)) frame=\(rect)")
                #expect(rect.minY >= 0 && rect.maxY <= content.height)
            }
            #expect(feedback.bounds.contains(feedback.messageField.frame))
            #expect(feedback.bounds.contains(feedback.revealButton.frame))
            #expect(feedback.bounds.contains(feedback.closeButton.frame))
            #expect(feedback.messageField.frame.width > 0)
            #expect(feedback.revealButton.isEnabled && feedback.closeButton.isEnabled)
            if width == Int(minimum.width) {
                let drawing = try #require(feedback.messageField.cell).drawingRect(forBounds: feedback.messageField.bounds)
                let measured = (text as NSString).size(withAttributes: [.font: font]).width * LayoutFit.margin
                #expect(measured <= drawing.width, "the short stem must remain fully readable at minimum")
            }
            if width >= naturalTransition && width <= naturalTransition + 1 {
                let drawing = try #require(feedback.messageField.cell).drawingRect(forBounds: feedback.messageField.bounds)
                let measured = (text as NSString).size(withAttributes: [.font: font]).width * LayoutFit.margin
                #expect(measured <= drawing.width,
                        "short full name must fit at its natural transition width=\(width): text=\(measured) drawing=\(drawing)")
            }
        }
        #expect(try Data(contentsOf: context.first) == originalSource)
        #expect(try Data(contentsOf: target).isEmpty == false)
        let panel = context.topLeft(feedback)
        #expect(abs(panel.midX - (context.content.bounds.width - 64) / 2) <= 1)
        #expect(feedback.frame.height == 36)
        #expect(feedback.tick.frame.minX == 12)
        #expect(feedback.revealButton.frame.minX == feedback.messageField.frame.maxX + 10)
        #expect(feedback.closeButton.frame.minX == feedback.revealButton.frame.maxX + 10)
        let drawing = try #require(feedback.messageField.cell).drawingRect(forBounds: feedback.messageField.bounds)
        let measured = (text as NSString).size(withAttributes: [.font: font]).width * LayoutFit.margin
        #expect(measured <= drawing.width)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerSaveCopyStartedAtMinimumKeepsActions() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(window.contentMinSize)
        window.makeKeyAndOrderFront(nil)
        let sourceBytes = try Data(contentsOf: context.first)
        var revealed: [URL] = []
        controller.annotateRevealInFinder = { revealed.append($0) }
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        guard case .saved(let url) = await task.value else { Issue.record("Save Copy did not save"); return }
        let feedback = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        let content = context.content.bounds
        #expect(content.size == window.contentMinSize)
        #expect(context.topLeft(feedback).minX >= 0 && context.topLeft(feedback).maxX <= content.width)
        #expect(feedback.messageField.frame.width > 0)
        #expect(feedback.messageField.accessibilityLabel() == String(format: String(localized: "Saved as %@"), url.lastPathComponent))
        for button in [feedback.revealButton, feedback.closeButton] {
            let center = context.content.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
            let hit = context.content.hitTest(center)
            #expect(hit === button || hit?.isDescendant(of: button) == true)
            #expect(button.isEnabled)
            #expect(context.topLeft(button).minX >= 0 && context.topLeft(button).maxX <= content.width)
        }
        feedback.revealButton.performClick(nil)
        #expect(revealed == [url])
        feedback.closeButton.performClick(nil)
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
        #expect(window.firstResponder === controller.canvas)
        #expect(try Data(contentsOf: context.first) == sourceBytes)
        #expect(try Data(contentsOf: url).isEmpty == false)
    }

    @Test(.timeLimit(.minutes(5))) func issue1060ViewerBilingualLongNamesFitExportAndSaveCopy() async throws {
        let english = "pre" + String(repeating: "a", count: 190) + "end.png"
        let chinese = "开头始" + String(repeating: "长", count: 59) + "终点末.png"
        #expect(english.utf8.count == 200)
        #expect(chinese.utf8.count == 199)
        for name in [english, chinese] {
            for saveCopy in [false, true] {
                for startAtMinimum in [false, true] {
                    let context = try await Issue690Context(existing: saveCopy ? [name] : [])
                    defer { context.close() }
                    let controller = try await context.open(fakeUI: false)
                    let window = try #require(controller.window)
                    window.setContentSize(startAtMinimum ? window.contentMinSize : NSSize(width: 960, height: 640))
                    window.makeKeyAndOrderFront(nil)
                    let source = saveCopy ? context.folder.appendingPathComponent(name) : context.first
                    if saveCopy {
                        controller.open(source)
                        try await waitUntil("long copy source", timeout: .seconds(60)) {
                            controller.session.imageStatus == .showing && controller.session.imageLoader.fileURL == source
                        }
                    }
                    let before = try Data(contentsOf: source)
                    var revealed: [URL] = []
                    controller.annotateRevealInFinder = { revealed.append($0) }
                    let saved: URL
                    if saveCopy {
                        controller.requestSaveEditedCopy()
                        let task = try #require(controller.editedCopyTask)
                        guard case .saved(let url) = await task.value else {
                            Issue.record("long Save Copy did not save"); return
                        }
                        saved = url
                    } else {
                        let target = context.folder.appendingPathComponent(name)
                        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
                            destination: { source, _, _ in
                                let binding = ExportSavePanelBinding(source: source)
                                binding.filename(name, confirmed: true, displayedURL: target)
                                try binding.validate(target)
                                return try binding.complete(response: .OK, selectedURL: target)
                            })
                        controller.requestExport()
                        try await waitUntil("long export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
                        controller.activeExportSheet?.submit()
                        saved = target
                        try await waitUntil("long export persisted", timeout: .seconds(60)) {
                            FileManager.default.fileExists(atPath: saved.path)
                                && context.views(AnnotateSaveConfirmationView.self).first?.fileName == name
                        }
                    }
                    #expect(saved.lastPathComponent.utf8.count <= 208)
                    #expect(try Data(contentsOf: saved).isEmpty == false)
                    #expect(try Data(contentsOf: source) == before)
                    let feedback = try #require(context.views(AnnotateSaveConfirmationView.self).first)
                    #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
                    let full = String(format: String(localized: "Saved as %@"), saved.lastPathComponent)
                    #expect(feedback.messageField.stringValue == full)
                    #expect(feedback.messageField.accessibilityLabel() == full)
                    #expect(feedback.messageField.accessibilityHelp() == full)
                    #expect(feedback.messageField.toolTip == full)
                    let stem = (saved.lastPathComponent as NSString).deletingPathExtension
                    let ext = (saved.lastPathComponent as NSString).pathExtension
                    let preview = String(format: String(localized: "Saved as %@"),
                        String(stem.prefix(3)) + "…" + String(stem.suffix(3)) + "." + ext)
                    let font = try #require(feedback.messageField.font)
                    for width in [960, 640, Int(window.contentMinSize.width), 320, 384, 960] {
                        window.setContentSize(NSSize(width: CGFloat(width), height: 640))
                        let content = context.content.bounds
                        #expect(content.width == CGFloat(width))
                        for item in [feedback, feedback.tick, feedback.messageField,
                                     feedback.revealButton, feedback.closeButton] {
                            let rect = context.topLeft(item)
                            #expect(rect.minX >= 0 && rect.maxX <= content.width,
                                    "name=\(name) copy=\(saveCopy) width=\(width) item=\(type(of: item)) frame=\(rect)")
                        }
                        #expect(feedback.messageField.frame.width > 0)
                        #expect(feedback.revealButton.isEnabled && feedback.closeButton.isEnabled)
                        if width == Int(window.contentMinSize.width) {
                            let drawing = try #require(feedback.messageField.cell).drawingRect(forBounds: feedback.messageField.bounds)
                            let measured = (preview as NSString).size(withAttributes: [.font: font]).width * LayoutFit.margin
                            #expect(measured <= drawing.width,
                                    "compact message must render both stem ends: required=\(measured) available=\(drawing.width)")
                            func rendered(_ value: String) throws -> Data {
                                let field = feedback.messageField
                                field.stringValue = value
                                defer { field.stringValue = full }
                                let rep = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
                                field.cacheDisplay(in: field.bounds, to: rep)
                                return try #require(rep.representation(using: .png, properties: [:]))
                            }
                            let baseline = try rendered(full)
                            let altPrefix = name.hasPrefix("pre") ? "bre" : "明亮新"
                            let altSuffix = stem.hasSuffix("end") ? "eno" : stem.hasSuffix("末") ? "新" : "teb"
                            let prefixName = altPrefix + String(stem.dropFirst(3)) + "." + ext
                            let suffixName = String(stem.dropLast(stem.hasSuffix("末") ? 1 : 3)) + altSuffix + "." + ext
                            #expect(try rendered(String(format: String(localized: "Saved as %@"), prefixName)) != baseline,
                                    "the actual compact bitmap must respond to visible stem-prefix glyphs")
                            #expect(try rendered(String(format: String(localized: "Saved as %@"), suffixName)) != baseline,
                                    "the actual compact bitmap must respond to visible stem-suffix glyphs")
                        }
                    }
                    feedback.revealButton.performClick(nil)
                    #expect(revealed == [saved])
                    feedback.closeButton.performClick(nil)
                    #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
                    #expect(window.firstResponder === controller.canvas)
                }
            }
        }
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerMinimumFeedbackRetiresAfterReplacementAndSourceChange() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.setContentSize(window.contentMinSize)
        window.makeKeyAndOrderFront(nil)
        controller.requestSaveEditedCopy()
        let firstTask = try #require(controller.editedCopyTask)
        guard case .saved(let firstURL) = await firstTask.value else { Issue.record("first copy did not save"); return }
        weak var oldView: AnnotateSaveConfirmationView?
        do {
            let firstView = try #require(context.views(AnnotateSaveConfirmationView.self).first)
            oldView = firstView
            #expect(firstView.messageField.accessibilityHelp() == String(format: String(localized: "Saved as %@"), firstURL.lastPathComponent))
            window.setContentSize(NSSize(width: 640, height: 480))
            controller.requestSaveEditedCopy()
            let secondTask = try #require(controller.editedCopyTask)
            guard case .saved(let secondURL) = await secondTask.value else { Issue.record("second copy did not save"); return }
            #expect(secondURL != firstURL)
            #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
            #expect(firstView.superview == nil)
            #expect(context.views(AnnotateSaveConfirmationView.self).first?.fileName == secondURL.lastPathComponent)
        }
        #expect(oldView == nil, "the replaced view and its frame observer must release")
        controller.open(context.second)
        try await waitUntil("replacement source shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
        window.setContentSize(window.contentMinSize)
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerHostCancelHasNoVisibleConfirmation() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.requestExport()
        try await waitUntil("cancel options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.cancel()
        try await waitUntil("cancel released", timeout: .seconds(60)) { controller.canExportFromMenu }
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
        controller.requestExport()
        try await waitUntil("stale options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        let stale = controller.activeExportSheet
        controller.open(context.second)
        stale?.submit()
        try await waitUntil("new source shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1060ViewerSaveCopyUsesSharedVisibleConfirmation() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        #expect(window.makeFirstResponder(controller.canvas))
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        let saved = await task.value
        guard case .saved(let url) = saved else { Issue.record("Save Copy did not save"); return }
        guard !context.views(AnnotateSaveConfirmationView.self).isEmpty else {
            Issue.record("the completed Viewer Save Copy has no visible confirmation")
            return
        }
        try await waitUntil("Save Copy confirmation", timeout: .seconds(60)) {
            context.views(AnnotateSaveConfirmationView.self).first?.messageField.stringValue.contains(url.lastPathComponent) == true
        }
        #expect(context.views(AnnotateSaveConfirmationView.self).count == 1)
        try #require(context.views(AnnotateSaveConfirmationView.self).first).closeButton.performClick(nil)
        #expect(context.views(AnnotateSaveConfirmationView.self).isEmpty)
        #expect(window.firstResponder === controller.canvas)
        controller.requestSaveEditedCopy()
        let secondTask = try #require(controller.editedCopyTask)
        guard case .saved = await secondTask.value else { Issue.record("repeat Save Copy did not save"); return }
        let closeOwned = try #require(context.views(AnnotateSaveConfirmationView.self).first)
        window.close()
        #expect(closeOwned.superview == nil)
    }
}
