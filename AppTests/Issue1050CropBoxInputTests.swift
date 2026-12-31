import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

@MainActor private final class CropInputMenuPresenter: ChromeMenuPresenting {
    var menu: NSMenu?
    func present(_ menu: NSMenu, from view: NSView) { self.menu = menu }
}

@MainActor private func cropInputSelect(_ controller: CanvasWindowController) throws -> CropRect {
    let canvas = controller.canvas
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 40, y: 30)),
                                          to: t.imageToView(CGPoint(x: 180, y: 240))))
    return try #require(controller.session.pendingCrop)
}

@MainActor private func cropInputGrid(in view: NSView?) -> GridBrowserView? {
    guard let view else { return nil }
    if let grid = view as? GridBrowserView { return grid }
    for child in view.subviews {
        if let grid = cropInputGrid(in: child) { return grid }
    }
    return nil
}

@MainActor @Suite(.serialized) struct Issue1050CropBoxInputTests {
    @Test(.timeLimit(.minutes(3))) func issue1050CropInputChromeZoomAndMoreKeepDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let canvas = controller.canvas
        let selected = try cropInputSelect(controller)
        let recipe = controller.session.editRecipe
        let presenter = CropInputMenuPresenter()
        controller.chromeOverlay.menuPresenter = presenter
        let tools = controller.chromeOverlay.tools
        let zoomIn = try #require(tools.first { $0.command == .zoomIn })
        let zoomOut = try #require(tools.first { $0.command == .zoomOut })
        let zoomMode = try #require(tools.first { $0.command == .actualPixels })
        let more = try #require(tools.first { $0.kind == .more })
        let sidebar = try #require(tools.first { $0.kind == .intent(.toggleSidebar) })
        let before = try #require(try canvas.internalCropRect())
        zoomIn.activate()
        let enlarged = try #require(try canvas.internalCropRect())
        #expect(enlarged.width > before.width && enlarged.height > before.height)
        zoomOut.activate()
        zoomMode.activate()
        let fit = try #require(presenter.menu?.items.first {
            $0.representedObject as? String == CommandID.fit.rawValue
        })
        #expect(NSApp.sendAction(try #require(fit.action), to: fit.target, from: fit))
        more.activate()
        #expect(presenter.menu?.title == String(localized: "More browse actions"))
        #expect(!sidebar.isEnabled)
        sidebar.activate()
        #expect(controller.session.hasCropDraft && controller.session.pendingCrop == selected)
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropInputChromeNavigationAndDropRetireDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let recipe = controller.session.editRecipe
        let tools = controller.chromeOverlay.tools
        let next = try #require(tools.first { $0.command == .next })
        let previous = try #require(tools.first { $0.command == .previous })
        let returnToGrid = try #require(tools.first { $0.kind == .intent(.returnToGrid) })
        _ = try cropInputSelect(controller)
        next.activate()
        try await waitUntil("next image from chrome", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.imageStatus == .showing
                && controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                    == context.second.resolvingSymlinksInPath()
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
        _ = try cropInputSelect(controller)
        previous.activate()
        try await waitUntil("previous image from chrome", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.imageStatus == .showing
                && controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                    == context.first.resolvingSymlinksInPath()
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
        _ = try cropInputSelect(controller)
        // ViewerDropView's onDrop callback enters here; the native NSDraggingInfo event is desktop smoke.
        controller.openInput([context.second])
        try await waitUntil("dropped image shown", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.imageStatus == .showing
                && controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                    == context.second.resolvingSymlinksInPath()
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
        _ = try cropInputSelect(controller)
        returnToGrid.activate()
        try await waitUntil("returned to folder from chrome", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.mode == .browsing
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropInputSidebarToolKeepsDraftInGridPreview() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let grid = try #require(cropInputGrid(in: controller.window?.contentView))
        controller.openGrantedFolder(context.folder)
        try await waitUntil("folder grid loaded", timeout: .seconds(30)) {
            controller.gridSearchAvailable && !grid.displayedItemIDs.isEmpty
        }
        let id = try #require(grid.displayedItemIDs.first)
        controller.session.select(id)
        grid.synchronizeSelection(controller.session.selection)
        #expect(controller.route(.enter, from: .key))
        try await waitUntil("grid preview settled", timeout: .seconds(30)) {
            controller.session.mode == .viewing && controller.session.previewSet != nil
                && controller.session.imageLoader.phase == .settled && controller.canvas.hasImage
        }
        let box = try cropInputSelect(controller)
        let recipe = controller.session.editRecipe
        let sidebar = try #require(controller.chromeOverlay.tools.first {
            $0.kind == .intent(.toggleSidebar)
        })
        #expect(sidebar.isEnabled)
        sidebar.activate()
        try await waitUntil("viewer sidebar shown", timeout: .seconds(30)) {
            controller.session.isViewerSidebarShown
        }
        #expect(controller.session.pendingCrop == box && controller.session.editRecipe == recipe)
        #expect(try controller.canvas.internalCropRect() != nil)
        sidebar.activate()
        try await waitUntil("viewer sidebar hidden", timeout: .seconds(30)) {
            !controller.session.isViewerSidebarShown
        }
        #expect(controller.session.hasCropDraft && controller.session.pendingCrop == box)
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
    }
}
