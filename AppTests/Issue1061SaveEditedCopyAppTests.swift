import AppKit
import ImageIO
import CryptoKit
import Testing
import UniformTypeIdentifiers
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI

private func issue1061Fixture(transparent: Bool = false) throws -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = try #require(CGContext(data: nil, width: 20, height: 30, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 15, width: 10, height: 15))
    context.setFillColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1)); context.fill(CGRect(x: 10, y: 15, width: 10, height: 15))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 10, height: 15))
    if !transparent {
        context.setFillColor(CGColor(red: 1, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 10, y: 0, width: 10, height: 15))
    }
    return try #require(context.makeImage())
}

private func issue1061Write(_ image: CGImage, to url: URL, type: UTType, gps: Bool = false) throws {
    let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = gps ? [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 37.0,
                                                                              kCGImagePropertyGPSLatitudeRef: "N"]] : [:]
    CGImageDestinationAddImage(target, image, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(target))
}

private func issue1061RGBA(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    let context = try #require(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return bytes
}

private final class Issue1061EngineSpy: ExportEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var observed: ExportOptions?
    var options: ExportOptions? { lock.withLock { observed } }
    func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        try ExportEncoder().inspect(source: source, recipe: recipe)
    }
    func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        lock.withLock { observed = options }
        return try ExportEncoder().encode(source: source, recipe: recipe, options: options)
    }
    func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int {
        try ExportEncoder().estimateBytes(source: source, recipe: recipe, options: options)
    }
}

@MainActor private func issue1061Open(_ context: Issue690Context, source: URL) async throws -> CanvasWindowController {
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(), preferencesStore: InMemoryDisplayPreferencesStore(),
        accessServices: Task { context.services }, motionPolicy: MotionPolicy(source: Issue349Motion()))
    context.controller = controller
    controller.window?.orderOut(nil)
    controller.openInput([source])
    try await waitUntil("source shown", timeout: .seconds(60)) {
        controller.session.imageStatus == .showing && controller.session.imageLoader.fileURL == source
    }
    return controller
}

private actor Issue1061Hold {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

private final class Issue1061FirstWriteRefusal: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func check(_ step: ExportWriteStep, _ url: URL) throws {
        guard step == .leaseAcquire && url.lastPathComponent == "a-edited.png" else { return }
        let first = lock.withLock { count += 1; return count == 1 }
        if first { throw ExportWriteError.permissionDenied }
    }
}

@MainActor @Suite(.serialized) struct Issue1061SaveEditedCopyAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1061DirectCollisionNumbersWithoutReplacingExistingFile() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let original = try Data(contentsOf: context.first)
        let occupied = context.folder.appendingPathComponent("a-edited.png")
        let occupiedBytes = Data("occupied".utf8)
        try occupiedBytes.write(to: occupied)
        let numbered = context.folder.appendingPathComponent("a-edited-2.png")
        #expect(try await controller.saveEditedCopy() == .saved(numbered))
        #expect(try Data(contentsOf: occupied) == occupiedBytes)
        #expect(try Data(contentsOf: context.first) == original)
        #expect(FileManager.default.fileExists(atPath: numbered.path))
    }

    @Test(.timeLimit(.minutes(3)), arguments: [true, false])
    func issue1061RepeatSavePlansUniqueNumberedCopy(_ grant: Bool) async throws {
        let context = try await Issue690Context(grant: grant)
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let original = try Data(contentsOf: context.first)
        var proposed: [String] = []
        controller.editedCopyPanel = { folder, name, _, _ in
            proposed.append(name)
            return folder.appendingPathComponent(name)
        }
        let first = context.folder.appendingPathComponent("a-edited.png")
        let second = context.folder.appendingPathComponent("a-edited-2.png")
        #expect(try await controller.saveEditedCopy() == .saved(first))
        #expect(try await controller.saveEditedCopy() == .saved(second))
        #expect(proposed == (grant ? [] : ["a-edited.png", "a-edited-2.png"]))
        #expect(try Data(contentsOf: context.first) == original)
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        let reopened = try #require(CGImageSourceCreateWithURL(second as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(reopened, 0, nil))
        #expect(image.width == 600 && image.height == 400)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061HelpReopensShortcutWindowInViewerContext() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let viewer = try #require(controller.window)
        viewer.makeKeyAndOrderFront(nil)
        var shortcuts: ShortcutWindow?
        var activeController: CanvasWindowController? = controller
        context.menu = CommandMenu(preferencesStore: InMemoryDisplayPreferencesStore(),
            openWithoutWindow: {}, openSettings: {}, openDiagnostics: {},
            openShortcuts: { shortcuts?.show() }, windowController: { activeController })
        let menu = try #require(NSApp.mainMenu)
        shortcuts = ShortcutWindow(menu: menu,
            appearanceAdapter: WindowAppearanceAdapter(preferencesStore: InMemoryDisplayPreferencesStore()))
        defer { shortcuts?.window.close() }
        let save = try context.item("annotate.save.menu")
        let shortcutWindow = try #require(shortcuts?.window)
        shortcutWindow.animationBehavior = .none
        func labels(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(labels)
        }
        func openHelp() throws -> [String] {
            try context.perform("help.keyboard-shortcuts.menu")
            return labels(try #require(shortcutWindow.contentView))
        }
        #expect(try context.enabled("annotate.save.menu"))
        #expect(save.title == String(localized: "Save Copy"))
        #expect(try openHelp().contains("Save Copy"))
        shortcutWindow.close()
        viewer.makeKeyAndOrderFront(nil)
        controller.enterAnnotateMode()
        context.mark()
        #expect(try context.enabled("annotate.save.menu"))
        #expect(save.title == String(localized: "Save Annotated Copy"))
        // A Help command can arrive while another utility window holds key focus.
        // The viewer remains the visible image context for the shortcut directory.
        let utility = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        utility.animationBehavior = .none
        utility.isReleasedWhenClosed = false
        defer { utility.close() }
        utility.makeKeyAndOrderFront(nil)
        activeController = nil
        #expect(try openHelp().contains("Save Annotated Copy"))
        #expect(!labels(try #require(shortcutWindow.contentView)).contains("Save Copy"))
        shortcutWindow.close()
        viewer.makeKeyAndOrderFront(nil)
        activeController = controller
        context.ui.answer = .discard
        controller.leaveAnnotateMode(.escape, proceed: {})
        #expect(!controller.session.isAnnotating)
        #expect(try context.enabled("annotate.save.menu"))
        #expect(save.title == String(localized: "Save Copy"))
        #expect(try openHelp().contains("Save Copy"))
    }

    @Test(.timeLimit(.minutes(3))) func issue1061ShortcutCatalogNamesCurrentSaveContext() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let menu = try #require(NSApp.mainMenu)
        func saveRow(_ language: EntryPointLanguage) throws -> ShortcutRow {
            try #require(ShortcutCatalog(menu: menu, language: language).cards.flatMap(\.rows).first {
                $0.sources.map(\.id) == ["menu:Save Annotated Copy"]
            })
        }
        #expect(try context.enabled("annotate.save.menu"))
        #expect(try saveRow(.english).name == "Save Copy")
        #expect(try saveRow(.simplifiedChinese).name == "保存副本")
        controller.enterAnnotateMode()
        context.mark()
        #expect(try context.enabled("annotate.save.menu"))
        #expect(try saveRow(.english).name == "Save Annotated Copy")
        #expect(try saveRow(.simplifiedChinese).name == "存储标注副本")
        #expect(try saveRow(.english).keycaps == ["⌘", "S"])
    }

    @Test(.timeLimit(.minutes(3))) func issue1061AppKitCommandSUsesTheSingleFileItem() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        let original = try Data(contentsOf: context.first)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1))
        #expect(try context.enabled("annotate.save.menu"))
        #expect(try #require(NSApp.mainMenu).performKeyEquivalent(with: event))
        let task = try #require(controller.editedCopyTask)
        let copy = context.folder.appendingPathComponent("a-edited.png")
        #expect(await task.value == .saved(copy))
        #expect(try Data(contentsOf: context.first) == original)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(try context.enabled("annotate.save.menu"))
    }

    @Test(.timeLimit(.minutes(3))) func issue1061NativeSaveHasOneKeyAndBilingualContextLabels() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let item = try context.item("annotate.save.menu")
        let menu = try #require(NSApp.mainMenu)
        func descendants(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { [$0] + ($0.submenu.map(descendants) ?? []) }
        }
        let matches = descendants(menu).filter {
            $0.keyEquivalent == "s" && $0.keyEquivalentModifierMask == [.command]
        }
        #expect(matches.count == 1 && matches.first === item)
        let english = try captureCatalog("en")
        let chinese = try captureCatalog("zh-Hans")
        #expect(english["Save Copy"] == "Save Copy" && chinese["Save Copy"] == "保存副本")
        #expect(english["Save Annotated Copy"] == "Save Annotated Copy")
        #expect(chinese["Save Annotated Copy"] == "存储标注副本")
        let font = NSFont.menuFont(ofSize: 0)
        let available = (NSScreen.main?.visibleFrame.width ?? 800) - 160
        for title in ["Save Copy", "保存副本", "Save Annotated Copy", "存储标注副本"] {
            let measured = (title as NSString).size(withAttributes: [.font: font]).width
            #expect(measured < available, "menu title \(title) needs \(measured) pt of \(available) pt")
        }
        #expect(try context.enabled("annotate.save.menu"))
        let englishRow = ShortcutCatalog(menu: menu, language: .english).cards
            .flatMap(\.rows).filter { $0.sources.map(\.id) == ["menu:Save Annotated Copy"] }
        let chineseRow = ShortcutCatalog(menu: menu, language: .simplifiedChinese).cards
            .flatMap(\.rows).filter { $0.sources.map(\.id) == ["menu:Save Annotated Copy"] }
        #expect(englishRow.count == 1 && englishRow.first?.name == "Save Copy")
        #expect(chineseRow.count == 1 && chineseRow.first?.name == "保存副本")
        #expect(englishRow.first?.keycaps == ["⌘", "S"] && chineseRow.first?.keycaps == ["⌘", "S"])
        controller.enterAnnotateMode()
        #expect(try !context.enabled("annotate.save.menu"))
        #expect(item.title == String(localized: "Save Annotated Copy"))
    }

    @Test(.timeLimit(.minutes(3))) func issue1061NativeFileSaveRoutesViewerAndAnnotateContexts() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.window?.orderFront(nil)
        let item = try context.item("annotate.save.menu")
        #expect(item.keyEquivalent == "s" && item.keyEquivalentModifierMask == [.command])
        #expect(try context.enabled("annotate.save.menu"))
        #expect(item.title == String(localized: "Save Copy"))
        let original = try Data(contentsOf: context.first)
        try context.perform("annotate.save.menu")
        let viewerTask = try #require(controller.editedCopyTask)
        let viewerCopy = context.folder.appendingPathComponent("a-edited.png")
        #expect(await viewerTask.value == .saved(viewerCopy))
        #expect(try Data(contentsOf: context.first) == original)
        #expect(FileManager.default.fileExists(atPath: viewerCopy.path))
        context.ui.saved.removeAll()

        controller.enterAnnotateMode()
        #expect(try !context.enabled("annotate.save.menu"))
        #expect(item.title == String(localized: "Save Annotated Copy"))
        context.mark()
        #expect(try context.enabled("annotate.save.menu"))
        try context.perform("annotate.save.menu")
        try await waitUntil("annotated copy saved", timeout: .seconds(60)) { context.ui.saved.count == 1 }
        let annotatedCopy = context.folder.appendingPathComponent("a-annotated.png")
        #expect(context.ui.saved == [annotatedCopy])
        #expect(controller.session.isAnnotating)
        #expect(controller.session.annotateMode?.needsPrompt == false)
        #expect(try Data(contentsOf: context.first) == original)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061RegrantPresentationKeepsCopyPurposeInBothLocales() throws {
        let folder = URL(fileURLWithPath: "/tmp/MadoRegrantFixture")
        let english = try captureCatalog("en")
        let chinese = try captureCatalog("zh-Hans")
        let viewerEN = try? FolderRegrantPurpose.editedCopy.presentation(folder: folder, localize: { english[$0] ?? $0 })
        let viewerZH = try? FolderRegrantPurpose.editedCopy.presentation(folder: folder, localize: { chinese[$0] ?? $0 })
        let annotatedEN = try? FolderRegrantPurpose.annotatedCopy.presentation(folder: folder, localize: { english[$0] ?? $0 })
        let annotatedZH = try? FolderRegrantPurpose.annotatedCopy.presentation(folder: folder, localize: { chinese[$0] ?? $0 })
        #expect(viewerEN?.title == "Grant Folder Access")
        #expect(viewerEN?.prompt == "Grant Folder")
        #expect(viewerEN?.message == "Mado isn't allowed to write in this folder.")
        #expect(viewerZH?.title == "授权文件夹访问")
        #expect(viewerZH?.prompt == "授权文件夹")
        #expect(viewerZH?.message == "Mado 没有写入此文件夹的权限。")
        #expect(annotatedEN?.message == "To save the annotated copy in “MadoRegrantFixture”, grant access to this folder again.")
        #expect(annotatedZH?.message == "To save the annotated copy in “MadoRegrantFixture”, grant access to this folder again.")
    }

    @Test(.timeLimit(.minutes(3))) func issue1061ViewerRegrantRetriesTheSameRootOnce() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let sourceBytes = try Data(contentsOf: context.first)
        let refusal = Issue1061FirstWriteRefusal()
        controller.editedCopyWriterHook = { try refusal.check($0, $1) }
        context.ui.regrant = { $0 }
        let output = context.folder.appendingPathComponent("a-edited.png")
        #expect(try await controller.saveEditedCopy() == .saved(output))
        #expect(refusal.calls == 2)
        #expect(context.ui.regrantPurposes == [.editedCopy])
        #expect(context.ui.regrantRequests.map { $0.resolvingSymlinksInPath().path }
                == [context.folder.resolvingSymlinksInPath().path])
        #expect(context.ui.panelRequests.isEmpty)
        let saved = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let pixels = try #require(CGImageSourceCreateImageAtIndex(saved, 0, nil))
        #expect(pixels.width == 600 && pixels.height == 400)
        #expect(try Data(contentsOf: context.first) == sourceBytes)
    }

    @Test(.timeLimit(.minutes(3)), arguments: ["retryRefused", "otherFolder"])
    func issue1061ViewerRegrantFallbackKeepsSource(_ answer: String) async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let sourceBytes = try Data(contentsOf: context.first)
        let other = context.base.appendingPathComponent("Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        context.ui.regrant = { answer == "otherFolder" ? other : $0 }
        controller.editedCopyWriterHook = { step, url in
            if step == .leaseAcquire && url.lastPathComponent == "a-edited.png" {
                throw ExportWriteError.permissionDenied
            }
        }
        var panelCalls = 0
        controller.editedCopyPanel = { _, _, _, _ in panelCalls += 1; return nil }
        #expect(try await controller.saveEditedCopy() == .cancelled)
        #expect(context.ui.regrantPurposes == [.editedCopy])
        #expect(context.ui.regrantRequests.map { $0.resolvingSymlinksInPath().path }
                == [context.folder.resolvingSymlinksInPath().path])
        #expect(panelCalls == 1)
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("a-edited.png").path))
        #expect(try Data(contentsOf: context.first) == sourceBytes)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061QueuedCommandAbandonsChangedSourceAndRecipe() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.window?.orderFront(nil)
        controller.rotate(.right, actionName: "Rotate Right")
        let aBytes = try Data(contentsOf: context.first)
        let bBytes = try Data(contentsOf: context.second)
        let spy = Issue1061EngineSpy()
        controller.editedCopyEngine = spy
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }

        controller.requestSaveEditedCopy()
        controller.open(context.second)
        let first = try #require(controller.editedCopyTask)
        #expect(await first.value == .cancelled)
        #expect(spy.options == nil)
        #expect(feedback.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("a-edited.png").path))
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("b-edited.png").path))
        #expect(try Data(contentsOf: context.first) == aBytes)
        #expect(try Data(contentsOf: context.second) == bBytes)

        try await waitUntil("second shown", timeout: .seconds(30)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        controller.rotate(.right, actionName: "Rotate Right")
        controller.requestSaveEditedCopy()
        // #1065 fix1: the menu's rotate waits while a Save Copy runs; a recipe change reaching the session still
        // abandons the queued command.
        controller.rotate(.left, actionName: "Rotate Left")
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
        controller.session.rotate(.left, undoManager: controller.window?.undoManager, actionName: "Rotate Left")
        let second = try #require(controller.editedCopyTask)
        #expect(await second.value == .cancelled)
        #expect(spy.options == nil)
        #expect(feedback.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("b-edited.png").path))
    }

    @Test(.timeLimit(.minutes(3))) func issue1061CommandAdmissionAndRotatedPixels() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.window?.orderFront(nil)
        let spy = Issue1061EngineSpy()
        controller.editedCopyEngine = spy
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }
        let original = try Data(contentsOf: context.first)
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        let target = context.folder.appendingPathComponent("a-edited.png")
        #expect(await task.value == .saved(target))
        #expect(feedback == [.saved(target)])
        let saved = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(saved, 0, nil))
        #expect(image.width == 600 && image.height == 400)
        #expect(try Data(contentsOf: context.first) == original)

        try FileManager.default.removeItem(at: target)
        controller.showGrid()
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        #expect(controller.editedCopyTask == nil)
        #expect(!FileManager.default.fileExists(atPath: target.path))

        controller.session.imageLoader.close()
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        #expect(controller.editedCopyTask == nil)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061CommandRejectsSheetAnnotateAndUnsupportedStill() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        window.orderFront(nil)
        let spy = Issue1061EngineSpy()
        controller.editedCopyEngine = spy
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        #expect(window.attachedSheet === sheet)
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        #expect(controller.editedCopyTask == nil)
        window.endSheet(sheet)
        try await waitUntil("save sheet ended") { window.attachedSheet == nil }

        #expect(window.makeFirstResponder(controller.canvas))
        controller.enterAnnotateMode()
        #expect(controller.session.isAnnotating)
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        #expect(controller.editedCopyTask == nil)

        let gif = context.folder.appendingPathComponent("still.gif")
        try issue1061Write(issue1061Fixture(), to: gif, type: .gif)
        controller.open(gif)
        try await waitUntil("GIF shown", timeout: .seconds(30)) {
            controller.session.imageLoader.fileURL == gif && controller.session.imageStatus == .showing
        }
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        #expect(controller.editedCopyTask == nil)
        #expect(spy.options == nil)
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("still-edited.png").path))
    }

    @Test(.timeLimit(.minutes(3))) func issue1061CommandWritesCapturedLiteralPixelsOnce() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let source = context.folder.appendingPathComponent("corners.png")
        try issue1061Write(issue1061Fixture(), to: source, type: .png)
        let original = try Data(contentsOf: source)
        let controller = try await issue1061Open(context, source: source)
        controller.window?.orderFront(nil)
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1061Hold()
        controller.editedCopyWriterHook = { step, _ in if step == .move { await hold.wait() } }
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        try await waitUntil("command writer held", timeout: .seconds(30)) { await hold.entered }
        #expect(!controller.canSaveEditedCopyFromMenu)
        controller.requestSaveEditedCopy()
        await hold.release()
        let target = context.folder.appendingPathComponent("corners-edited.png")
        #expect(await task.value == .saved(target))
        let output = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 30 && image.height == 20)
        #expect(try issue1061RGBA(image, x: 5, y: 5)[2] > 180)
        #expect(try issue1061RGBA(image, x: 25, y: 5)[0] > 180)
        #expect(try Data(contentsOf: source) == original)
        #expect(!FileManager.default.fileExists(atPath: context.folder.appendingPathComponent("a-edited.png").path))
    }
    @Test(.timeLimit(.minutes(3))) func issue1061ViewerPNGCopyUsesCapturedRecipeAndPreservesSource() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let before = try Data(contentsOf: context.first)
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(!controller.session.editRecipe.isIdentity)

        let result: SaveEditedCopyResult
        do { result = try await controller.saveEditedCopy() }
        catch {
            Issue.record("Save Edited Copy unexpectedly threw: \(error)")
            return
        }
        let expected = context.folder.appendingPathComponent("a-edited.png")
        #expect(result == .saved(expected))
        let output = try #require(CGImageSourceCreateWithURL(expected as CFURL, nil))
        #expect(CGImageSourceGetType(output) as String? == UTType.png.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 600 && image.height == 400)
        #expect(try Data(contentsOf: context.first) == before)
    }

    @Test(.timeLimit(.minutes(4))) func issue1061FixedFormatsPixelsAndMetadata() async throws {
        for (type, ext, transparent, expectedExt) in [
            (UTType.jpeg, "jpg", false, "jpg"), (UTType.png, "png", false, "png"),
            (UTType.png, "png", true, "png"), (UTType.tiff, "tiff", false, "png")
        ] {
            let context = try await Issue690Context()
            defer { context.close() }
            let source = context.folder.appendingPathComponent("corners.\(ext)")
            try issue1061Write(issue1061Fixture(transparent: transparent), to: source, type: type, gps: type == .jpeg)
            let sourceHash = SHA256.hash(data: try Data(contentsOf: source))
            let controller = try await issue1061Open(context, source: source)
            controller.rotate(.right, actionName: "Rotate Right")
            let result = try await controller.saveEditedCopy()
            let output = context.folder.appendingPathComponent("corners-edited.\(expectedExt)")
            #expect(result == .saved(output))
            let imageSource = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
            #expect(CGImageSourceGetType(imageSource) as String? == (expectedExt == "jpg" ? UTType.jpeg.identifier : UTType.png.identifier))
            let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
            #expect(image.width == 30 && image.height == 20)
            let blue = try issue690Pixel(image, x: 5, y: 5)
            #expect(blue[2] > 180 && blue[0] < 70 && blue[1] < 70)
            let red = try issue690Pixel(image, x: 25, y: 5)
            #expect(red[0] > 180 && red[1] < 70 && red[2] < 70)
            let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
            #expect(props?[kCGImagePropertyGPSDictionary] == nil)
            if transparent { #expect(try issue1061RGBA(image, x: 5, y: 15)[3] == 0) }
            #expect(SHA256.hash(data: try Data(contentsOf: source)) == sourceHash)
        }
    }

    @Test(.timeLimit(.minutes(4))) func issue1061OpaqueHEICAndWebPUseFixedPNGFallback() async throws {
        let writable = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
        let readable = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        #expect(writable.contains(UTType.heic.identifier), "ImageIO HEIC write support is required for this witness")
        #expect(readable.contains("org.webmproject.webp"), "ImageIO WebP read support is required for this witness")

        let heicContext = try await Issue690Context()
        defer { heicContext.close() }
        let heicSource = heicContext.folder.appendingPathComponent("corners.heic")
        try issue1061Write(issue1061Fixture(), to: heicSource, type: .heic)
        let heicOriginal = SHA256.hash(data: try Data(contentsOf: heicSource))
        let heicOpened = try #require(CGImageSourceCreateWithURL(heicSource as CFURL, nil))
        #expect(CGImageSourceGetType(heicOpened) as String? == UTType.heic.identifier)
        let heicPixels = try #require(CGImageSourceCreateImageAtIndex(heicOpened, 0, nil))
        #expect(heicPixels.width == 20 && heicPixels.height == 30)
        #expect(try issue1061RGBA(heicPixels, x: 5, y: 5)[3] == 255)
        let heicController = try await issue1061Open(heicContext, source: heicSource)
        heicController.rotate(.right, actionName: "Rotate Right")
        let heicOutput = heicContext.folder.appendingPathComponent("corners-edited.png")
        #expect(try await heicController.saveEditedCopy() == .saved(heicOutput))
        let heicReopened = try #require(CGImageSourceCreateWithURL(heicOutput as CFURL, nil))
        #expect(CGImageSourceGetType(heicReopened) as String? == UTType.png.identifier)
        let heicResult = try #require(CGImageSourceCreateImageAtIndex(heicReopened, 0, nil))
        #expect(heicResult.width == 30 && heicResult.height == 20)
        let heicBlue = try issue1061RGBA(heicResult, x: 5, y: 5)
        let heicRed = try issue1061RGBA(heicResult, x: 25, y: 5)
        #expect(heicBlue[2] > heicBlue[0] && heicBlue[2] > heicBlue[1])
        #expect(heicRed[0] > heicRed[1] && heicRed[0] > heicRed[2])
        #expect(SHA256.hash(data: try Data(contentsOf: heicSource)) == heicOriginal)

        let webpContext = try await Issue690Context()
        defer { webpContext.close() }
        let webpSource = webpContext.folder.appendingPathComponent("pixel.webp")
        let webpBytes = try #require(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        try webpBytes.write(to: webpSource)
        let webpOriginal = SHA256.hash(data: try Data(contentsOf: webpSource))
        let webpOpened = try #require(CGImageSourceCreateWithURL(webpSource as CFURL, nil))
        #expect(CGImageSourceGetType(webpOpened) as String? == "org.webmproject.webp")
        let webpPixels = try #require(CGImageSourceCreateImageAtIndex(webpOpened, 0, nil))
        #expect(webpPixels.width == 1 && webpPixels.height == 1)
        let webpColor = try issue1061RGBA(webpPixels, x: 0, y: 0)
        #expect(webpColor[3] == 255)
        let webpController = try await issue1061Open(webpContext, source: webpSource)
        webpController.rotate(.right, actionName: "Rotate Right")
        let webpOutput = webpContext.folder.appendingPathComponent("pixel-edited.png")
        #expect(try await webpController.saveEditedCopy() == .saved(webpOutput))
        let webpReopened = try #require(CGImageSourceCreateWithURL(webpOutput as CFURL, nil))
        #expect(CGImageSourceGetType(webpReopened) as String? == UTType.png.identifier)
        let webpResult = try #require(CGImageSourceCreateImageAtIndex(webpReopened, 0, nil))
        #expect(webpResult.width == 1 && webpResult.height == 1)
        let savedWebpColor = try issue1061RGBA(webpResult, x: 0, y: 0)
        #expect(savedWebpColor[3] == 255)
        #expect(zip(webpColor.prefix(3), savedWebpColor.prefix(3)).allSatisfy { abs(Int($0) - Int($1)) <= 5 })
        #expect(SHA256.hash(data: try Data(contentsOf: webpSource)) == webpOriginal)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061ExistingTargetAndPanelChoicesPreserveBytesAndEdits() async throws {
        let context = try await Issue690Context(grant: false)
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let original = try Data(contentsOf: context.first)
        let target = context.folder.appendingPathComponent("someone-else.png")
        try Data("existing".utf8).write(to: target)
        controller.editedCopyPanel = { _, _, _, _ in target }
        #expect(try await controller.saveEditedCopy() == .failed(.write(.targetExists)))
        #expect(try Data(contentsOf: target) == Data("existing".utf8))
        controller.editedCopyPanel = { _, _, _, _ in context.first }
        #expect(try await controller.saveEditedCopy() == .failed(.write(.sourceIsTarget)))
        controller.editedCopyPanel = { _, _, _, _ in nil }
        #expect(try await controller.saveEditedCopy() == .cancelled)
        #expect(try Data(contentsOf: context.first) == original)
        #expect(!controller.session.editRecipe.isIdentity)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061WriterFailureAndHeldSaveKeepCurrentViewer() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let original = try Data(contentsOf: context.first)
        controller.editedCopyWriterHook = { step, _ in if step == .move { throw ExportWriteError.diskFull } }
        #expect(try await controller.saveEditedCopy() == .failed(.write(.diskFull)))
        #expect(try Data(contentsOf: context.first) == original)
        #expect(!controller.session.editRecipe.isIdentity)
        let target = context.folder.appendingPathComponent("a-edited.png")
        #expect(!FileManager.default.fileExists(atPath: target.path))

        let hold = Issue1061Hold()
        controller.editedCopyWriterHook = { step, _ in if step == .move { await hold.wait() } }
        let pending = Task { try await controller.saveEditedCopy() }
        try await waitUntil("writer held", timeout: .seconds(30)) { await hold.entered }
        #expect(try await controller.saveEditedCopy() == .cancelled)
        // #1065: leaving the unsaved rotation asks first; 不保存 moves on while the held copy is still writing.
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await waitUntil("second image shown", timeout: .seconds(30)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
        }
        await hold.release()
        #expect(try await pending.value == .saved(target))
        #expect(controller.session.imageLoader.fileURL == context.second)
        #expect(controller.session.editRecipe.isIdentity)
        let reopened = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(reopened, 0, nil))
        #expect(image.width == 600 && image.height == 400)
        #expect(try Data(contentsOf: context.first) == original)
    }

    @Test(.timeLimit(.minutes(3))) func issue1061FixedOptionsAndOneFailureFeedback() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let spy = Issue1061EngineSpy()
        controller.editedCopyEngine = spy
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(try await controller.saveEditedCopy() == .saved(context.folder.appendingPathComponent("a-edited.png")))
        let options = try #require(spy.options)
        #expect(options.format == .png && options.size == .original)
        #expect(options.jpegQuality == 85 && options.metadata == .removeGPS)

        try FileManager.default.removeItem(at: context.folder.appendingPathComponent("a-edited.png"))
        controller.window?.orderFront(nil)
        controller.editedCopyWriterHook = { step, _ in if step == .move { throw ExportWriteError.diskFull } }
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }
        controller.requestSaveEditedCopy()
        controller.requestSaveEditedCopy()
        try await waitUntil("one failure delivered") { feedback.count == 1 }
        #expect(feedback == [.failed(.write(.diskFull))])
    }

    @Test(.timeLimit(.minutes(3))) func issue1061DeniedRootUsesPanelAndCancellationKeepsEdit() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        let original = try Data(contentsOf: context.first)
        let fallback = context.folder.appendingPathComponent("chosen.png")
        controller.editedCopyWriterHook = { step, url in
            if step == .leaseAcquire && url.lastPathComponent == "a-edited.png" {
                throw ExportWriteError.permissionDenied
            }
        }
        var panelCalls = 0
        controller.editedCopyPanel = { folder, name, type, _ in
            panelCalls += 1
            #expect(folder.standardizedFileURL == context.folder.standardizedFileURL,
                    "folder=\(folder) expected=\(context.folder)")
            #expect(name == "a-edited.png", "name=\(name)")
            #expect(type == .png)
            return nil
        }
        #expect(try await controller.saveEditedCopy() == .cancelled)
        #expect(panelCalls == 1)
        #expect(context.ui.regrantPurposes == [.editedCopy])
        #expect(try Data(contentsOf: context.first) == original)
        #expect(!controller.session.editRecipe.isIdentity)
        controller.editedCopyPanel = { _, _, _, _ in fallback }
        #expect(try await controller.saveEditedCopy() == .saved(fallback))
        #expect(FileManager.default.fileExists(atPath: fallback.path))
        #expect(try Data(contentsOf: context.first) == original)
    }
}
