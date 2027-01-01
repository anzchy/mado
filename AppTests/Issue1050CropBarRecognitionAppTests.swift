import AppKit
import ImageIO
import Testing
import MadoCore
@testable import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #1050 slice 2, audit r3 M3 and M4: automatic text recognition never stays stopped.

@MainActor private final class RecognitionMotion: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

private actor RecognitionLeases: AccessLeasing {
    func acquire(_ request: AccessRequest) -> AccessLease {
        switch request {
        case .fileGrant(let url), .root(_, let url): AccessLease(url: url, rootID: nil)
        }
    }
    func release(_ lease: AccessLease) {}
}

private actor RecognitionPipeline: ImagePipeline {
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

private actor RecognitionCalls {
    private(set) var sizes: [CGSize] = []
    func record(_ data: Data) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let image = source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        sizes.append(CGSize(width: image?.width ?? 0, height: image?.height ?? 0))
    }
}

/// Holds recipe renders until released.
private actor RecognitionRenderGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var entered = 0
    func execute(_ work: @escaping @Sendable () throws -> CGImage) async throws -> CGImage {
        entered += 1
        if !open { await withCheckedContinuation { waiting.append($0) } }
        return try work()
    }
    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

private func recognitionResult(_ text: String) -> TextRecognitionResult {
    let line = TextRecognitionLine(text: text, box: CGRect(x: 0.1, y: 0.4, width: 0.8, height: 0.3))
    return TextRecognitionResult(text: text, characterCount: text.count, engine: .onDevice, isEmpty: false,
                                 lines: [line])
}

@MainActor private func recognitionController() async throws -> CanvasWindowController {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecognitionMotion()))
    let bytes = Data(repeating: 255, count: 8 * 6 * 4)
    let image = try #require(CGImage(width: 8, height: 6, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 8 * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent))
    let pipeline = RecognitionPipeline(image: image)
    let leases = RecognitionLeases(), url = URL(fileURLWithPath: "/tmp/issue1050-bar-text.png")
    controller.session.openImage(url, maximumPixelSize: 8) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    try await waitUntil("8×6 image settled") {
        controller.session.imageLoader.phase == .settled && controller.canvas.hasImage
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: image, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    return controller
}

@MainActor private func lineTexts(_ adapter: ViewerSelectTextAdapter) -> [String] {
    adapter.selection.lines.map(\.text)
}

@MainActor @Suite(.serialized) struct Issue1050CropBarRecognitionAppTests {
    // M3: a backdrop published while a draft is open, with open and end in one main-actor turn, used to leave
    // recognition stopped until some later backdrop.
    @Test(.timeLimit(.minutes(1))) func issue1050CropBarSameTurnDraftWithBackdropRestartsRecognition() async throws {
        let controller = try await recognitionController()
        defer { controller.window?.close() }
        let adapter = controller.selectTextAdapter
        adapter.cancel()
        let calls = RecognitionCalls()
        adapter.recognise = { data, _ in
            await calls.record(data)
            return recognitionResult("fresh")
        }
        #expect(try controller.canvas.beginInternalCrop())
        controller.canvas.synchronizeViewport()
        try controller.canvas.cancelInternalCrop()
        try await waitUntil("recognition ran after the draft") { await calls.sizes.count >= 1 }
        try await waitUntil("lines installed") { lineTexts(adapter) == ["fresh"] }
        #expect(await calls.sizes == [CGSize(width: 8, height: 6)])
    }

    // M4: a pass that finds no current recognition input (a cancelled render has not returned yet) is tried
    // again when that render ends.
    @Test(.timeLimit(.minutes(1))) func issue1050CropBarRecognitionRetriesAfterStaleRenderEnds() async throws {
        let controller = try await recognitionController()
        defer { controller.window?.close() }
        let adapter = controller.selectTextAdapter
        adapter.cancel()
        let calls = RecognitionCalls()
        adapter.recognise = { data, _ in
            await calls.record(data)
            return recognitionResult("identity")
        }
        let gate = RecognitionRenderGate()
        controller.canvas.recipeRenderExecutor = { work in try await gate.execute(work) }
        controller.rotate(.right, actionName: "Rotate Right")
        try await waitUntil("rotated render waiting") { await gate.entered == 1 }
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        controller.undo(undo)
        #expect(controller.session.editRecipe.isIdentity)
        // The identity frame is shown and a pass is scheduled; it gives up while the cancelled render is out.
        try await waitUntil("pass scheduled") { adapter.recognitionTask != nil }
        try await waitUntil("pass gave up") { adapter.recognitionTask == nil }
        #expect(await calls.sizes.isEmpty)
        await gate.release()
        try await waitUntil("recognition ran after the stale render ended") { await calls.sizes.count >= 1 }
        try await waitUntil("lines installed") { lineTexts(adapter) == ["identity"] }
        #expect(await calls.sizes == [CGSize(width: 8, height: 6)])
    }
}
