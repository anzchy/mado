import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoMacUI

@MainActor @Suite(.serialized) struct Issue1060ExportIntegrationTests {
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
