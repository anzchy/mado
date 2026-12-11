import AppKit
import Testing
import MadoApplication
import MadoCore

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
}
