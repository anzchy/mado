import AppKit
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
