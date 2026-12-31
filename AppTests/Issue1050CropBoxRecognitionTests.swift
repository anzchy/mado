import AppKit
import ImageIO
import Testing
import MadoCore
@testable import MadoApplication
import MadoInfrastructure
import MadoMacUI

@MainActor private final class CropBoxMotion: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

private actor CropBoxLeases: AccessLeasing {
    func acquire(_ request: AccessRequest) -> AccessLease {
        switch request {
        case .fileGrant(let url), .root(_, let url): AccessLease(url: url, rootID: nil)
        }
    }
    func release(_ lease: AccessLease) {}
}

private actor CropBoxPipeline: ImagePipeline {
    let image: CGImage
    let item = ItemID.ephemeral(UUID())
    let revision = FileRevision(byteCount: 1, modificationDate: nil)
    init(image: CGImage) { self.image = image }
    func request(for fileURL: URL, maximumPixelSize: Int) -> ImageDecodeRequest {
        ImageDecodeRequest(fileURL: fileURL, maximumPixelSize: maximumPixelSize,
            renderKey: RenderKey(itemID: item, revision: revision, maximumPixelSize: maximumPixelSize))
    }
    func image(for request: ImageDecodeRequest) throws -> DecodedImage {
        DecodedImage(image: image, sourcePixelSize: CGSize(width: 8, height: 6),
            formatIdentifier: "public.png", revision: revision, itemID: item)
    }
}

private actor CropBoxTextGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var entry: CheckedContinuation<Void, Never>?
    private var didEnter = false
    func wait() async {
        didEnter = true
        entry?.resume(); entry = nil
        await withCheckedContinuation { continuation = $0 }
    }
    func untilEntered() async {
        if didEnter { return }
        await withCheckedContinuation { entry = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

@MainActor private func cropBoxTextController() async throws -> CanvasWindowController {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: CropBoxMotion()))
    let bytes = Data(repeating: 255, count: 8 * 6 * 4)
    let image = CGImage(width: 8, height: 6, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 8 * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    let pipeline = CropBoxPipeline(image: image)
    let leases = CropBoxLeases(), url = URL(fileURLWithPath: "/tmp/issue1050-box-text.png")
    controller.session.openImage(url, maximumPixelSize: 8) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<1000 {
        if controller.session.imageLoader.phase == .settled { break }
        await Task.yield()
    }
    #expect(controller.session.imageLoader.phase == .settled)
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: image, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    return controller
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxOpeningAndCancellingClosesHeldTextRun() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    let gate = CropBoxTextGate()
    controller.recogniseTextAdapter.recognise = { _, _ in
        await gate.wait()
        return TextRecognitionResult(text: "stale", characterCount: 5, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await gate.untilEntered()
    #expect(try controller.canvas.beginInternalCrop())
    try controller.canvas.cancelInternalCrop()
    for _ in 0..<1000 { if controller.recogniseTextAdapter.model?.isRunning == false { break }; await Task.yield() }
    #expect(controller.recogniseTextAdapter.model?.isRunning == false,
            "the held run must be retired before the recogniser returns")
    await gate.release()
    await controller.recogniseTextAdapter.recognitionTask?.value
    for _ in 0..<100 { if controller.recogniseTextAdapter.model?.isRunning != true { break }; await Task.yield() }
    #expect(controller.recogniseTextAdapter.model?.notice == nil)
    #expect(controller.recogniseTextAdapter.canStart)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxOpeningAndCancellingClosesFinishedTextPanel() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    controller.recogniseTextAdapter.recognise = { _, _ in
        TextRecognitionResult(text: "stale", characterCount: 5, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    controller.recogniseTextAdapter.model?.openPanel()
    #expect(controller.recogniseTextAdapter.panelEditor != nil)
    #expect(try controller.canvas.beginInternalCrop())
    try controller.canvas.cancelInternalCrop()
    for _ in 0..<100 { if controller.recogniseTextAdapter.panelEditor == nil { break }; await Task.yield() }
    #expect(controller.recogniseTextAdapter.panelEditor == nil)
    #expect(!controller.recogniseTextAdapter.hasPanelKeyRouting)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxEpochAloneClosesFinishedTextPanel() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    controller.recogniseTextAdapter.recognise = { _, _ in
        TextRecognitionResult(text: "stale", characterCount: 5, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    controller.recogniseTextAdapter.model?.openPanel()
    #expect(controller.recogniseTextAdapter.panelEditor != nil)
    controller.session.recognitionInputEpoch &+= 1
    for _ in 0..<1000 { if controller.recogniseTextAdapter.panelEditor == nil { break }; await Task.yield() }
    #expect(controller.recogniseTextAdapter.panelEditor == nil)
    #expect(!controller.recogniseTextAdapter.hasPanelKeyRouting)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxWindowKeysStayWithDraft() async throws {
    let controller = try await cropBoxTextController()
    let window = try #require(controller.window)
    defer { window.close() }
    let canvas = controller.canvas
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 1)),
                                          to: t.imageToView(CGPoint(x: 5, y: 5))))
    _ = window.makeFirstResponder(canvas)
    func press(_ code: UInt16, _ text: String, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text,
            isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }
    try press(124, "\u{F703}")
    #expect(controller.session.pendingCrop?.x == 2)
    let recipe = controller.session.editRecipe
    let generation = controller.session.imageLoader.generation
    for (code, key, flags) in [
        (UInt16(49), " ", NSEvent.ModifierFlags()),
        (UInt16(24), "+", NSEvent.ModifierFlags()),
        (UInt16(27), "-", NSEvent.ModifierFlags()),
        (UInt16(6), "z", NSEvent.ModifierFlags.command),
        (UInt16(15), "r", NSEvent.ModifierFlags.command),
        (UInt16(51), "\u{7f}", NSEvent.ModifierFlags()),
        (UInt16(116), "\u{F72C}", NSEvent.ModifierFlags()),
    ] {
        try press(code, key, flags: flags)
        #expect(controller.session.hasCropDraft)
        #expect(controller.session.editRecipe == recipe)
        #expect(controller.session.imageLoader.generation == generation)
    }
    try press(53, "\u{1b}")
    #expect(!controller.session.hasCropDraft)
}

// MARK: - #1050 fix2 F1: the automatic text recognition on the canvas holds while a Crop draft is open.

private actor CropBoxSelectCalls {
    private(set) var sizes: [CGSize] = []
    func record(_ data: Data) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        sizes.append(CGSize(width: image?.width ?? 0, height: image?.height ?? 0))
    }
}

private func cropBoxSelectResult() -> TextRecognitionResult {
    let line = TextRecognitionLine(text: "Hello", box: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.3))
    return TextRecognitionResult(text: "Hello", characterCount: 5, engine: .onDevice, isEmpty: false, lines: [line])
}

@MainActor private func cropBoxSelectOverlays(_ controller: CanvasWindowController) -> [ImageTextSelectionOverlay] {
    controller.canvas.subviews.compactMap { $0 as? ImageTextSelectionOverlay }
}

@MainActor private func cropBoxWait(_ what: String, _ condition: () async -> Bool) async throws {
    for _ in 0..<1000 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)")
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxOpeningHoldsRunningAutomaticTextPassAndCancelRestartsIt() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    let adapter = controller.selectTextAdapter
    adapter.cancel()
    let gate = CropBoxTextGate(), calls = CropBoxSelectCalls()
    adapter.recognise = { data, intent in
        #expect(intent == .selectOnImage)
        await calls.record(data)
        if await calls.sizes.count == 1 { await gate.wait() }
        return cropBoxSelectResult()
    }
    adapter.backdropChanged(controller.canvas.backdropFrame)
    await gate.untilEntered()
    let held = try #require(adapter.recognitionTask)
    #expect(try controller.canvas.beginInternalCrop())
    await gate.release()
    await held.value
    #expect(adapter.selection.lines.isEmpty, "a result that returns during the draft is not installed")
    #expect(!adapter.hasSelection)
    #expect(cropBoxSelectOverlays(controller).allSatisfy { $0.selection?.lines.isEmpty != false })
    // A backdrop published during the draft (zoom, pan, appearance) schedules nothing.
    adapter.backdropChanged(controller.canvas.backdropFrame)
    #expect(adapter.recognitionTask == nil)
    #expect(await calls.sizes.count == 1)

    try controller.canvas.cancelInternalCrop()
    try await cropBoxWait("recognition after Cancel") { await calls.sizes.count == 2 }
    try await cropBoxWait("lines after Cancel") { !adapter.selection.lines.isEmpty }
    #expect(await calls.sizes == [CGSize(width: 8, height: 6), CGSize(width: 8, height: 6)])
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxOpeningCancelsScheduledAutomaticTextPass() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    let adapter = controller.selectTextAdapter
    adapter.cancel()
    let calls = CropBoxSelectCalls()
    adapter.recognise = { data, _ in
        await calls.record(data)
        return cropBoxSelectResult()
    }
    adapter.backdropChanged(controller.canvas.backdropFrame)
    let scheduled = try #require(adapter.recognitionTask)
    #expect(try controller.canvas.beginInternalCrop())
    await scheduled.value
    #expect(await calls.sizes.isEmpty, "a pass scheduled before the draft never starts during it")
    #expect(adapter.selection.lines.isEmpty && adapter.recognitionTask == nil)
    #expect(controller.session.hasCropDraft)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxOpeningClearsTextSelectionAndCopyDoesNothing() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    let adapter = controller.selectTextAdapter
    adapter.cancel()
    adapter.recognise = { _, _ in cropBoxSelectResult() }
    let board = NSPasteboard(name: .init("mado.issue1050.crop-copy.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    adapter.pasteboard = board
    board.clearContents(); board.setString("sentinel", forType: .string)
    adapter.selection.geometry = ImageTextGeometry(transform: controller.canvas.backdropFrame.transform,
                                                   imageSize: controller.canvas.backdropFrame.sourceSize)
    adapter.selection.lines = cropBoxSelectResult().lines
    let box = adapter.selection.geometry.viewRect(CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.3))
    #expect(adapter.selection.begin(at: CGPoint(x: box.minX + 0.5, y: box.midY)))
    adapter.selection.drag(to: CGPoint(x: box.maxX - 0.5, y: box.midY))
    #expect(adapter.hasSelection)
    let item = NSMenuItem(title: "Copy", action: #selector(CanvasInputBridge.copy(_:)), keyEquivalent: "c")
    #expect(controller.canvas.validateMenuItem(item))

    #expect(try controller.canvas.beginInternalCrop())
    #expect(!adapter.hasSelection, "the draft holds the selection at once, before any observer runs")
    #expect(!controller.canvas.validateMenuItem(item))
    #expect(NSApp.sendAction(#selector(NSText.copy(_:)), to: controller.canvas, from: item))
    controller.canvas.onCopyAction?()
    #expect(board.string(forType: .string) == "sentinel")
    try await cropBoxWait("selection cleared") { adapter.selection.lines.isEmpty }
    #expect(adapter.selection.selectedText == nil)
    #expect(adapter.recognitionTask == nil)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxAcceptRestartsAutomaticTextPassOnAcceptedRecipe() async throws {
    let controller = try await cropBoxTextController()
    defer { controller.window?.close() }
    let adapter = controller.selectTextAdapter
    adapter.cancel()
    let calls = CropBoxSelectCalls()
    adapter.recognise = { data, _ in
        await calls.record(data)
        return cropBoxSelectResult()
    }
    let canvas = controller.canvas
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 1)),
                                          to: t.imageToView(CGPoint(x: 5, y: 5))))
    #expect(adapter.recognitionTask == nil)
    #expect(try canvas.confirmInternalCrop(undoManager: controller.window?.undoManager))
    await canvas.waitForRecipeRenders()
    try await cropBoxWait("recognition after Accept") { await calls.sizes.count >= 1 }
    try await cropBoxWait("lines after Accept") { !adapter.selection.lines.isEmpty }
    #expect(await calls.sizes.allSatisfy { $0 == CGSize(width: 4, height: 4) },
            "only the accepted 4×4 output is read, never the frame shown before it")
}
