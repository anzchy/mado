import AppKit
import ImageIO
import MadoApplication
import MadoMacUI
import Testing

@MainActor private func cropBarGrid(in view: NSView?) -> GridBrowserView? {
    guard let view else { return nil }
    if let grid = view as? GridBrowserView { return grid }
    for child in view.subviews {
        if let grid = cropBarGrid(in: child) { return grid }
    }
    return nil
}

@MainActor @Suite(.serialized) struct Issue1050CropBarAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarMenuAndShortcutOpenDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let menuItem = try context.item("viewer.crop.menu")
        #expect(menuItem.title == String(localized: "Crop…"))
        #expect(menuItem.keyEquivalent == "k")
        #expect(menuItem.keyEquivalentModifierMask == [.command])
        #expect(context.menu.validateMenuItem(menuItem))
        let more = context.menu.makeViewerMoreMenu(fileName: "a.png")
        let moreItem = try #require(more.items.first { $0.accessibilityIdentifier() == "viewer.more.crop" })
        #expect(moreItem.action == menuItem.action)
        #expect(context.menu.validateMenuItem(moreItem))
        try context.perform("viewer.crop.menu")
        #expect(controller.session.hasCropDraft)
        #expect(controller.chromeOverlay.groups.allSatisfy { $0.isHidden })
        #expect(controller.window?.firstResponder === controller.canvas)
        controller.cancelCrop()
        let window = try #require(controller.window)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "k",
            charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        #expect(try #require(NSApp.mainMenu).performKeyEquivalent(with: key))
        #expect(controller.session.hasCropDraft)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarCancelAndAcceptRestoreChromeAndFocus() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let original = controller.canvas.backdropFrame.transform
        try context.perform("viewer.crop.menu")
        let cancel = try #require(controller.cropBar.cancelKeyView as? NSButton)
        #expect(window.makeFirstResponder(cancel))
        let returned = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        cancel.keyDown(with: returned)
        #expect(!controller.session.hasCropDraft)
        #expect(controller.chromeOverlay.groups.allSatisfy { !$0.isHidden })
        #expect(window.firstResponder === controller.canvas)
        #expect(controller.canvas.backdropFrame.transform.origin == original.origin)
        #expect(controller.canvas.backdropFrame.transform.zoom == original.zoom)

        let more = context.menu.makeViewerMoreMenu(fileName: "a.png")
        let item = try #require(more.items.first { $0.accessibilityIdentifier() == "viewer.more.crop" })
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(controller.session.hasCropDraft)
        let frame = controller.canvas.backdropFrame
        let start = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width / 4, y: frame.sourceSize.height / 4))
        let end = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width * 3 / 4,
                                                      y: frame.sourceSize.height * 3 / 4))
        #expect(try controller.canvas.selectInternalCrop(from: start, to: end))
        #expect(controller.cropBar.pixelSize == controller.canvas.internalCropPixelSize)
        let accept = try #require(controller.cropBar.acceptKeyView as? NSButton)
        accept.performClick(nil)
        #expect(!controller.session.hasCropDraft)
        #expect(controller.session.editRecipe.crop != nil)
        #expect(controller.chromeOverlay.groups.allSatisfy { !$0.isHidden })
        #expect(window.firstResponder === controller.canvas)
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        #expect(undo.title == String(localized: "Undo Crop"))
        controller.undo(undo)
        #expect(controller.session.editRecipe.crop == nil)
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(redo))
        #expect(redo.title == String(localized: "Redo Crop"))
        controller.redo(redo)
        #expect(controller.session.editRecipe.crop != nil)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarFitsLongSizeInBothLanguagesAndThemes() async throws {
        for (locale, cancel, accept) in [("zh-Hans", "取消", "确认"), ("en", "Cancel", "Accept")] {
            for theme in [NSAppearance.Name.aqua, .darkAqua] {
                let bar = ViewerCropBar(frame: NSRect(x: 0, y: 0, width: 440, height: 360)) {
                    switch $0 { case "Cancel": cancel; case "Accept": accept; default: $0 }
                }
                bar.appearance = NSAppearance(named: theme)
                bar.pixelSize = CGSize(width: 12000, height: 12000)
                bar.layoutSubtreeIfNeeded()
                let cancelButton = try #require(bar.cancelKeyView as? NSButton)
                let acceptButton = try #require(bar.acceptKeyView as? NSButton)
                let glass = try #require(bar.subviews.first { $0 is NSVisualEffectView })
                #expect(glass.frame.minY == 14 && glass.layer?.cornerRadius == 10)
                #expect(cancelButton.frame.height == 28 && acceptButton.frame.height == 28)
                #expect(acceptButton.frame.minX - cancelButton.frame.maxX == 6)
                #expect(cancelButton.layer?.cornerRadius == 6 && acceptButton.layer?.cornerRadius == 6)
                #expect(cancelButton.frame.minX >= 0 && acceptButton.frame.maxX <= bar.bounds.maxX)
                for button in [cancelButton, acceptButton] {
                    let textWidth = (button.title as NSString).size(withAttributes: [.font: try #require(button.font)]).width
                    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                        textWidth: textWidth, frame: button.frame.size), view: button, shown: button.title,
                        locale: locale, test: "issue1050CropBarFitsLongSizeInBothLanguagesAndThemes")
                }
                let output = layoutEvidenceDirectory().appendingPathComponent("crop-bar", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let bitmap = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(!png.isEmpty)
                try png.write(to: output.appendingPathComponent("\(locale)-\(theme.rawValue).png"))
            }
        }
        let appURL = Bundle(for: ExportOptionsSheet.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("Mado.app")
        let app = try #require(Bundle(url: appURL))
        for (locale, expected) in [("en", ["Crop…", "Accept", "Cancel", "Undo Crop", "Redo Crop"]),
                                   ("zh-Hans", ["裁剪…", "确认", "取消", "撤销裁剪", "重做裁剪"])] {
            let url = try #require(app.url(forResource: locale, withExtension: "lproj"))
            let bundle = try #require(Bundle(url: url))
            for (key, value) in zip(["Crop…", "Accept", "Cancel", "Undo Crop", "Redo Crop"], expected) {
                #expect(bundle.localizedString(forKey: key, value: nil, table: "Localizable") == value)
            }
        }
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarFitsMinimumViewerWidth() throws {
        for (locale, cancel, accept) in [("zh-Hans", "取消", "确认"), ("en", "Cancel", "Accept")] {
            for theme in [NSAppearance.Name.aqua, .darkAqua] {
                let bar = ViewerCropBar(frame: NSRect(x: 0, y: 0, width: 238, height: 168)) {
                    switch $0 { case "Cancel": cancel; case "Accept": accept; default: $0 }
                }
                bar.appearance = NSAppearance(named: theme)
                bar.pixelSize = CGSize(width: 12000, height: 12000)
                bar.layoutSubtreeIfNeeded()
                let glass = try #require(bar.subviews.first { $0 is NSVisualEffectView })
                let size = try #require(bar.subviews.first { $0.accessibilityIdentifier() == "viewer.crop.size" } as? NSTextField)
                #expect(glass.frame.minX >= 0 && glass.frame.maxX <= bar.bounds.maxX,
                        "\(locale) \(theme.rawValue): bar fits the 238-point viewer")
                #expect(size.font?.pointSize == 12, "\(locale): the design's size font, never scaled down")
                if size.isHidden {
                    // Too narrow for the size: it is left out of the bar and stays with accessibility.
                    #expect(bar.accessibilityValue() as? String == "12000 × 12000")
                } else {
                    expectLayoutFits(layoutLabelMeasure(size.stringValue, font: try #require(size.font),
                                                        frame: size.frame.size),
                                     view: size, shown: size.stringValue, locale: locale,
                                     test: "issue1050CropBarFitsMinimumViewerWidth")
                }
                for button in [try #require(bar.cancelKeyView as? NSButton), try #require(bar.acceptKeyView as? NSButton)] {
                    let textWidth = (button.title as NSString).size(withAttributes: [.font: try #require(button.font)]).width
                    expectLayoutFits(layoutButtonMeasure(intrinsicWidth: button.intrinsicContentSize.width,
                        textWidth: textWidth, frame: button.frame.size), view: button, shown: button.title,
                        locale: locale, test: "issue1050CropBarFitsMinimumViewerWidth")
                }
                let output = layoutEvidenceDirectory().appendingPathComponent("crop-bar", isDirectory: true)
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
                let bitmap = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
                bar.cacheDisplay(in: bar.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                #expect(!png.isEmpty)
                try png.write(to: output.appendingPathComponent("238-\(locale)-\(theme.rawValue).png"))
            }
        }
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarFitsWithSidebarAndInspector() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let grid = try #require(cropBarGrid(in: window.contentView))
        controller.openGrantedFolder(context.folder)
        try await waitUntil("crop layout folder loaded") {
            controller.gridSearchAvailable && !grid.displayedItemIDs.isEmpty
        }
        let id = try #require(grid.displayedItemIDs.first)
        controller.session.select(id)
        grid.synchronizeSelection(controller.session.selection)
        #expect(controller.route(.enter, from: .key))
        try await waitUntil("crop layout preview settled") {
            controller.session.mode == .viewing && controller.session.previewSet != nil && controller.canvas.hasImage
        }
        let sidebar = try #require(controller.chromeOverlay.tools.first { $0.kind == .intent(.toggleSidebar) })
        sidebar.activate()
        try await waitUntil("crop layout sidebar shown") { controller.session.isViewerSidebarShown }
        controller.showInspector(true)
        window.setContentSize(NSSize(width: 238, height: 168))
        // Crop… is offered once the frame on screen is current (a preview still being refined is not).
        try await waitUntil("crop offered at the narrowest viewer") { try context.enabled("viewer.crop.menu") }
        #expect(controller.canvas.bounds.width == 238, "the narrowest viewer the window allows")
        try context.perform("viewer.crop.menu")
        controller.cropBar.pixelSize = CGSize(width: 12000, height: 12000)
        controller.cropBar.layoutSubtreeIfNeeded()
        let glass = try #require(controller.cropBar.subviews.first { $0 is NSVisualEffectView })
        #expect(!controller.cropBar.isHidden && controller.session.hasCropDraft)
        #expect(glass.frame.minX >= 0 && glass.frame.maxX <= controller.cropBar.bounds.maxX)
        #expect(controller.canvas.backdropFrame.transform.imageToView(
            CGPoint(x: controller.canvas.backdropFrame.sourceSize.width,
                    y: controller.canvas.backdropFrame.sourceSize.height)).y
            < controller.canvas.bounds.height - 64)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarExportMenuUsesAcceptedCropWithoutWritingSource() async throws {
        let context = try await Issue690Context(size: CGSize(width: 400, height: 600))
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let source = try Data(contentsOf: context.first)
        try context.perform("viewer.crop.menu")
        let frame = controller.canvas.backdropFrame
        let start = frame.transform.imageToView(CGPoint(x: 50, y: 100))
        let end = frame.transform.imageToView(CGPoint(x: 250, y: 400))
        #expect(try controller.canvas.selectInternalCrop(from: start, to: end))
        let selection = try #require(controller.session.pendingCrop)
        (try #require(controller.cropBar.acceptKeyView as? NSButton)).performClick(nil)
        #expect(controller.session.editRecipe.crop == selection)
        let target = context.folder.appendingPathComponent("crop-export.png")
        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })
        try context.perform("viewer.export.menu")
        try await waitUntil("crop export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("crop export written", timeout: .seconds(60)) { FileManager.default.fileExists(atPath: target.path) }
        let imageSource = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
        #expect(image.width == selection.width && image.height == selection.height)
        #expect(try Data(contentsOf: context.first) == source)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarAvailabilityMatchesRotateAndFlip() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let crop = try context.item("viewer.crop.menu")
        let rotate = try context.item("viewer.rotate-left.menu")
        let flip = try context.item("viewer.flip-horizontal.menu")
        func equalAvailability() {
            #expect(context.menu.validateMenuItem(crop) == context.menu.validateMenuItem(rotate))
            #expect(context.menu.validateMenuItem(crop) == context.menu.validateMenuItem(flip))
        }
        equalAvailability()
        let window = try #require(controller.window)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        equalAvailability()
        #expect(!context.menu.validateMenuItem(crop))
        window.endSheet(sheet)
        try await waitUntil("crop sheet dismissed") { window.attachedSheet == nil }
        try context.perform("viewer.crop.menu")
        equalAvailability()
        #expect(!context.menu.validateMenuItem(crop))
        controller.cancelCrop()
        controller.enterAnnotateMode()
        equalAvailability()
        #expect(!context.menu.validateMenuItem(crop))
        context.ui.answer = .discard
        try context.key("\u{1b}", code: 53)
        try await waitUntil("crop Annotate Mode left") { !controller.session.isAnnotating }
        controller.showGrid()
        equalAvailability()
        #expect(!context.menu.validateMenuItem(crop))
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropBarRetiresOnImageReplacementAndFailure() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        try context.perform("viewer.crop.menu")
        #expect(!controller.cropBar.isHidden)
        controller.open(context.second)
        try await waitUntil("crop second image shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
        #expect(controller.chromeOverlay.groups.allSatisfy { !$0.isHidden })
        try context.perform("viewer.crop.menu")
        controller.canvas.showFailure()
        #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
    }
}
