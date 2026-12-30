import AppKit
import ImageIO
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

@MainActor private final class RecipeTextMotion: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue992TextServiceReceivesFullResolutionCutoutPixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    var fullBytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<4 {
        fullBytes.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    let full = recipeTextImage(width: 4, height: 6, pixels: fullBytes)
    let preview = recipeTextImage(width: 2, height: 3,
        pixels: Array(repeating: [UInt8(90), 10, 20, 255], count: 6).flatMap { $0 })
    let pipeline = RecipeTextFullPipeline(full: full, preview: preview)
    let leases = RecipeTextLeases(), url = URL(fileURLWithPath: "/tmp/issue992-text.png")
    controller.session.openImage(url, maximumPixelSize: 2) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(controller.session.imageLoader.phase == .settled)
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 4, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    _ = try controller.session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6,
                                          undoManager: window.undoManager, actionName: "Cut-out")
    controller.canvas.refreshEditRecipe()
    await controller.canvas.waitForRecipeRenders()
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "joined", characterCount: 6, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let data = try #require(await payload.data)
    #expect(await payload.intent == .explicit)
    let decoded = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
    #expect(sent.width == 4 && sent.height == 4)
    var kept: [UInt8] = []
    for y in [0, 1, 4, 5] { for x in 0..<4 {
        kept.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    #expect(recipeTextBytes(sent) == kept)
}

private actor RecipeTextLeases: AccessLeasing {
    func acquire(_ request: AccessRequest) -> AccessLease {
        switch request {
        case .fileGrant(let url), .root(_, let url): AccessLease(url: url, rootID: nil)
        }
    }
    func release(_ lease: AccessLease) {}
}

private actor RecipeTextPipeline: ImagePipeline {
    let image: CGImage
    let item = ItemID.ephemeral(UUID())
    let revision = FileRevision(byteCount: 1, modificationDate: nil)
    init(image: CGImage) { self.image = image }
    func request(for fileURL: URL, maximumPixelSize: Int) -> ImageDecodeRequest {
        ImageDecodeRequest(fileURL: fileURL, maximumPixelSize: maximumPixelSize,
            renderKey: RenderKey(itemID: item, revision: revision, maximumPixelSize: maximumPixelSize))
    }
    func image(for request: ImageDecodeRequest) throws -> DecodedImage {
        DecodedImage(image: image, sourcePixelSize: CGSize(width: 6, height: 4),
            formatIdentifier: "public.png", revision: revision, itemID: item)
    }
}

private actor RecipeTextFullPipeline: ImagePipeline {
    enum FullMode { case normal, failed, stale }
    let full: CGImage
    let preview: CGImage
    let sourceSize: CGSize
    let fullThreshold: Int
    let item = ItemID.ephemeral(UUID())
    let revision = FileRevision(byteCount: 2, modificationDate: nil)
    let fullMode: FullMode
    private var holdingFull = false
    private var fullRequestCount = 0
    private var fullContinuation: CheckedContinuation<Void, Never>?
    private(set) var fullRequested = false
    private(set) var requestedMaximumPixelSizes: [Int] = []
    init(full: CGImage, preview: CGImage, sourceSize: CGSize? = nil, fullThreshold: Int? = nil,
         fullMode: FullMode = .normal) {
        self.full = full; self.preview = preview
        self.fullMode = fullMode
        self.sourceSize = sourceSize ?? CGSize(width: full.width, height: full.height)
        self.fullThreshold = fullThreshold ?? Int(max(self.sourceSize.width, self.sourceSize.height).rounded(.up))
    }
    func holdFullDecode() { holdingFull = true; fullRequested = false }
    func releaseFullDecode() {
        holdingFull = false
        fullContinuation?.resume()
        fullContinuation = nil
    }
    func request(for fileURL: URL, maximumPixelSize: Int) -> ImageDecodeRequest {
        ImageDecodeRequest(fileURL: fileURL, maximumPixelSize: maximumPixelSize,
            renderKey: RenderKey(itemID: item, revision: revision, maximumPixelSize: maximumPixelSize))
    }
    func image(for request: ImageDecodeRequest) async throws -> DecodedImage {
        requestedMaximumPixelSizes.append(request.maximumPixelSize)
        if request.maximumPixelSize >= fullThreshold {
            fullRequested = true
            fullRequestCount += 1
            if holdingFull { await withCheckedContinuation { fullContinuation = $0 } }
            if fullRequestCount > 1 && fullMode == .failed { throw RecipeTextRenderError.forced }
        }
        return DecodedImage(image: request.maximumPixelSize >= fullThreshold ? full : preview,
            sourcePixelSize: sourceSize,
            formatIdentifier: "public.png",
            revision: fullRequestCount > 1 && request.maximumPixelSize >= fullThreshold && fullMode == .stale
                ? FileRevision(byteCount: 99, modificationDate: nil) : revision, itemID: item)
    }
}

@Suite(.serialized) struct Issue992TextCutoutDecodeTests {
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["nil", "bounded", "stale", "full"])
func issue992TextCutoutRequiresCurrentFullDecode(_ mode: String) async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let preview = recipeTextImage(width: 2, height: 3,
        pixels: Array(repeating: [UInt8(80), 20, 30, 255], count: 6).flatMap { $0 })
    let full = recipeTextImage(width: mode == "bounded" ? 2 : 4, height: mode == "bounded" ? 3 : 6,
        pixels: Array(repeating: [UInt8(40), 50, 60, 255],
                      count: mode == "bounded" ? 6 : 24).flatMap { $0 })
    let pipeline = RecipeTextFullPipeline(full: full, preview: preview, sourceSize: CGSize(width: 4, height: 6),
        fullMode: mode == "nil" ? .failed : mode == "stale" ? .stale : .normal)
    let leases = RecipeTextLeases(), url = URL(fileURLWithPath: "/tmp/issue992-full-required.png")
    controller.session.openImage(url, maximumPixelSize: 2) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 4, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    _ = try controller.session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6,
                                          undoManager: window.undoManager, actionName: "Cut-out")
    controller.canvas.refreshEditRecipe()
    await controller.canvas.waitForRecipeRenders()
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "joined", characterCount: 6, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect((await payload.data == nil) == (mode != "full"))
    #expect(await pipeline.fullRequested)
}
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextReducedPreviewRightRotationOffsetCropSendsFullSourcePixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }

    var fullBytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<8 {
        fullBytes.append(contentsOf: [UInt8(10 + 20 * x), UInt8(15 + 30 * y), UInt8(x + y), 255])
    } }
    let full = recipeTextImage(width: 8, height: 6, pixels: fullBytes)
    let preview = recipeTextImage(width: 4, height: 3,
        pixels: Array(repeating: [UInt8(200), 10, 200, 255], count: 12).flatMap { $0 })
    let pipeline = RecipeTextFullPipeline(full: full, preview: preview)
    let leases = RecipeTextLeases(), url = URL(fileURLWithPath: "/tmp/issue1050-composed.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    #expect(controller.canvas.backdropFrame.image?.width == 4)
    controller.rotate(.right, actionName: "Rotate Right")
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    #expect(controller.canvas.backdropFrame.image?.width == 3)

    #expect((try? controller.canvas.beginInternalCrop()) == true)
    let transform = controller.canvas.backdropFrame.transform
    #expect((try? controller.canvas.selectInternalCrop(from: transform.imageToView(CGPoint(x: 2, y: 3)),
        to: transform.imageToView(CGPoint(x: 5, y: 5)))) == true)
    #expect((try? controller.canvas.confirmInternalCrop(undoManager: window.undoManager)) == true)
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.crop?.x == 2)
    #expect(controller.session.editRecipe.crop?.y == 3)
    #expect(controller.session.editRecipe.crop?.width == 3)
    #expect(controller.session.editRecipe.crop?.height == 2)
    #expect(controller.canvas.currentRecognitionInput != nil)

    let requestsBefore = await pipeline.requestedMaximumPixelSizes
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "composed", characterCount: 8, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let requestsAfter = await pipeline.requestedMaximumPixelSizes
    #expect(Array(requestsAfter.dropFirst(requestsBefore.count)) == [8])
    #expect(await pipeline.fullRequested)
    let data = try #require(await payload.data)
    #expect(await payload.intent == .explicit)
    let sourceRef = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(sourceRef, 0, nil))
    #expect(encoded.width == 3 && encoded.height == 2)
    // Hand-derived raw coordinates: (3,3),(3,2),(3,1) / (4,3),(4,2),(4,1).
    #expect(recipeTextBytes(encoded) == [
        70, 105, 6, 255, 70, 75, 5, 255, 70, 45, 4, 255,
        90, 105, 7, 255, 90, 75, 6, 255, 90, 45, 5, 255,
    ])
}

private actor RecipeTextGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var entered = false
    func wait() async {
        entered = true
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

private enum RecipeTextRenderError: Error { case forced }

private func recipeTextImage(width: Int, height: Int, pixels: [UInt8]) -> CGImage {
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func recipeTextBytes(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

private actor RecipeTextPayload {
    private(set) var data: Data?
    private(set) var intent: TextRecognitionIntent?
    func record(_ data: Data, intent: TextRecognitionIntent) {
        self.data = data
        self.intent = intent
    }
}

private func recipeTextRows(_ image: CGImage) -> [String] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    let colours: [[UInt8]] = [
        [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255],
        [255, 255, 0, 255], [255, 0, 255, 255], [0, 255, 255, 255],
    ]
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let offset = (y * image.width + x) * 4
            let colour = Array(bytes[offset..<offset + 4])
            return colours.firstIndex(of: colour).map { Array("ABCDEF")[$0] } ?? "?"
        })
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextServiceReceivesCurrentRotatedPixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    // Six distinct opaque source pixels, top row then bottom row.
    let source: [UInt8] = [
        255, 0, 0, 255,   0, 255, 0, 255,   0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ]
    let provider = try #require(CGDataProvider(data: Data(source) as CFData))
    let image = try #require(CGImage(width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 12, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let url = URL(fileURLWithPath: "/tmp/issue1050-colours.png")
    let pipeline = RecipeTextPipeline(image: image), leases = RecipeTextLeases()
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    controller.installImage(DecodedImage(image: image, sourcePixelSize: CGSize(width: 6, height: 4),
        formatIdentifier: "public.png"), fileURL: URL(fileURLWithPath: "/tmp/issue1050-colours.png"))
    controller.rotate(.right, actionName: "Rotate Right")
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    #expect(controller.canvas.backdropFrame.image?.width == 2)
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "rotated", characterCount: 7, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let data = try #require(await payload.data)
    #expect(await payload.intent == .explicit)
    let sourceRef = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(sourceRef, 0, nil))
    #expect(encoded.width == 2 && encoded.height == 3, "OCR must send the committed rotated frame")
    #expect(CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) != nil)
    #expect(recipeTextRows(encoded) == ["DA", "EB", "FC"])
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(sourceRef, 0, nil) as? [String: Any])
    let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] == nil)
    #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)
    #expect(properties[kCGImagePropertyTIFFDictionary as String] == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextFullSourceOffsetCropUsesLiteralPayloadPixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    var fullBytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<8 {
        fullBytes.append(contentsOf: [UInt8(10 + x * 20), UInt8(15 + y * 30), UInt8(x + y), 255])
    } }
    let full = recipeTextImage(width: 8, height: 6, pixels: fullBytes)
    var previewBytes: [UInt8] = []
    for y in 0..<3 { for x in 0..<4 {
        previewBytes.append(contentsOf: [UInt8(10 + x * 40), UInt8(15 + y * 60), UInt8(2 * (x + y)), 255])
    } }
    let preview = recipeTextImage(width: 4, height: 3, pixels: previewBytes)
    let pipeline = RecipeTextFullPipeline(full: full, preview: preview)
    let leases = RecipeTextLeases(), url = URL(fileURLWithPath: "/tmp/issue1050-offset.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    #expect(controller.canvas.backdropFrame.image?.width == 4)
    #expect((try? controller.canvas.beginInternalCrop()) == true)
    let transform = controller.canvas.backdropFrame.transform
    #expect((try? controller.canvas.selectInternalCrop(from: transform.imageToView(CGPoint(x: 3, y: 2)),
        to: transform.imageToView(CGPoint(x: 6, y: 4)))) == true)
    #expect((try? controller.canvas.confirmInternalCrop(undoManager: window.undoManager)) == true)
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.crop?.x == 3)
    #expect(controller.canvas.backdropFrame.image?.width == 2)
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "crop", characterCount: 4, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let data = try #require(await payload.data)
    let sourceRef = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(sourceRef, 0, nil))
    #expect(encoded.width == 3 && encoded.height == 2)
    #expect(recipeTextBytes(encoded) == [
        70, 75, 5, 255, 90, 75, 6, 255, 110, 75, 7, 255,
        70, 105, 6, 255, 90, 105, 7, 255, 110, 105, 8, 255,
    ])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextRejectsNewActionAfterRenderFailureThenRecovers() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let image = recipeTextImage(width: 3, height: 2, pixels: [
        255,0,0,255, 0,255,0,255, 0,0,255,255,
        255,255,0,255, 255,0,255,255, 0,255,255,255,
    ])
    let pipeline = RecipeTextPipeline(image: image), leases = RecipeTextLeases()
    let url = URL(fileURLWithPath: "/tmp/issue1050-failure.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.canvas.renderRecipe = { _, _ in throw RecipeTextRenderError.forced }
    controller.rotate(.right, actionName: "Rotate Right")
    #expect(!controller.recogniseTextAdapter.canStart, "old pixels while the recipe renders are not admitted")
    controller.recogniseText()
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    #expect(controller.canvas.backdropFrame.image != nil, "decoded fallback stays visible")
    #expect(!controller.recogniseTextAdapter.canStart)
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "wrong", characterCount: 5, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    #expect(await payload.data == nil)
    #expect(controller.session.imageLoader.presented?.key == key)
    controller.canvas.renderRecipe = EditRecipeRenderer.render
    controller.canvas.refreshEditRecipe()
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.recogniseTextAdapter.canStart)
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(await payload.data != nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextRecipeChangeDuringFullDecodeNeverSendsStalePixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let colour: [UInt8] = [40, 90, 150, 255]
    let full = recipeTextImage(width: 8, height: 6, pixels: Array(repeating: colour, count: 48).flatMap { $0 })
    let preview = recipeTextImage(width: 4, height: 3, pixels: Array(repeating: colour, count: 12).flatMap { $0 })
    let pipeline = RecipeTextFullPipeline(full: full, preview: preview), leases = RecipeTextLeases()
    let url = URL(fileURLWithPath: "/tmp/issue1050-deferred.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    await pipeline.holdFullDecode()
    let payload = RecipeTextPayload()
    let board = NSPasteboard(name: .init("mado.issue1050.decode.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    controller.recogniseTextAdapter.pasteboard = board
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "stale", characterCount: 5, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    for _ in 0..<200 {
        if await pipeline.fullRequested { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await pipeline.fullRequested)
    controller.rotate(.right, actionName: "Rotate Right")
    await controller.canvas.waitForRecipeRenders()
    await pipeline.releaseFullDecode()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(await payload.data == nil)
    #expect(board.string(forType: .string) == nil)
    #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let data = try #require(await payload.data)
    let ref = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(ref, 0, nil))
    #expect(encoded.width == 6 && encoded.height == 8)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextViewChangesKeepRunButRecipeChangeRetiresLateService() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let colour: [UInt8] = [80, 20, 200, 255]
    let image = recipeTextImage(width: 3, height: 2, pixels: Array(repeating: colour, count: 6).flatMap { $0 })
    let pipeline = RecipeTextPipeline(image: image), leases = RecipeTextLeases()
    let url = URL(fileURLWithPath: "/tmp/issue1050-service.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let board = NSPasteboard(name: .init("mado.issue1050.service.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    controller.recogniseTextAdapter.pasteboard = board
    let first = RecipeTextGate()
    controller.recogniseTextAdapter.recognise = { _, _ in
        await first.wait()
        return TextRecognitionResult(text: "view current", characterCount: 12, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    for _ in 0..<200 {
        if await first.entered { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await first.entered)
    controller.canvas.setFrameSize(CGSize(width: 560, height: 420))
    controller.canvas.magnify(by: 0.3, at: CGPoint(x: 160, y: 140))
    await first.release()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(board.string(forType: .string) == "view current")
    let second = RecipeTextGate()
    controller.recogniseTextAdapter.recognise = { _, _ in
        await second.wait()
        return TextRecognitionResult(text: "old recipe", characterCount: 10, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    for _ in 0..<200 {
        if await second.entered { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await second.entered)
    controller.flip(.horizontal, actionName: "Flip Horizontal")
    await controller.canvas.waitForRecipeRenders()
    await second.release()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(board.string(forType: .string) == "view current")
    #expect(controller.recogniseTextAdapter.model?.notice == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextRecipeChangeBlocksEditedPanelCopy() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let colour: [UInt8] = [30, 100, 170, 255]
    let image = recipeTextImage(width: 3, height: 2, pixels: Array(repeating: colour, count: 6).flatMap { $0 })
    let pipeline = RecipeTextPipeline(image: image), leases = RecipeTextLeases()
    let url = URL(fileURLWithPath: "/tmp/issue1050-panel.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let board = NSPasteboard(name: .init("mado.issue1050.panel.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    controller.recogniseTextAdapter.pasteboard = board
    controller.recogniseTextAdapter.recognise = { _, _ in
        TextRecognitionResult(text: "original", characterCount: 8, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(board.string(forType: .string) == "original")
    controller.recogniseTextAdapter.model?.openPanel()
    controller.recogniseTextAdapter.model?.edit("edited stale text")
    let overlay = try #require(window.contentView?.subviews.compactMap { $0 as? RecogniseTextOverlay }.first)
    let copyButton = try #require(overlay.panelView?.copyButton)
    controller.flip(.horizontal, actionName: "Flip Horizontal")
    await controller.canvas.waitForRecipeRenders()
    copyButton.performClick(nil)
    #expect(board.string(forType: .string) == "original")
    #expect(controller.recogniseTextAdapter.model?.panelText == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextBoundedDecodeFallsBackToSuccessfulRecipePreview() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255]
    let bounded = recipeTextImage(width: 4, height: 3, pixels: Array(repeating: red, count: 12).flatMap { $0 })
    let preview = recipeTextImage(width: 4, height: 3, pixels: Array(repeating: blue, count: 12).flatMap { $0 })
    let pipeline = RecipeTextFullPipeline(full: bounded, preview: preview,
        sourceSize: CGSize(width: 8, height: 6), fullThreshold: 8)
    let leases = RecipeTextLeases(), url = URL(fileURLWithPath: "/tmp/issue1050-bounded.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let key = try #require(controller.session.imageLoader.presented?.key)
    controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    #expect((try? controller.canvas.beginInternalCrop()) == true)
    let transform = controller.canvas.backdropFrame.transform
    #expect((try? controller.canvas.selectInternalCrop(from: transform.imageToView(CGPoint(x: 2, y: 2)),
        to: transform.imageToView(CGPoint(x: 6, y: 4)))) == true)
    #expect((try? controller.canvas.confirmInternalCrop(undoManager: window.undoManager)) == true)
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.canvas.backdropFrame.image?.width == 2)
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "preview", characterCount: 7, engine: .onDevice, isEmpty: false)
    }
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    let data = try #require(await payload.data)
    let ref = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(ref, 0, nil))
    #expect(encoded.width == 2 && encoded.height == 1)
    #expect(recipeTextBytes(encoded) == blue + blue)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TextUndoRedoDuringEncodeNeverSendsOrCopiesOldPixels() async throws {
    _ = NSApplication.shared
    let unavailable = Task<AccessServices, Error> { throw CancellationError() }
    let controller = CanvasWindowController(pipeline: ImageIOPipeline(),
        preferencesStore: InMemoryDisplayPreferencesStore(), accessServices: unavailable,
        motionPolicy: MotionPolicy(source: RecipeTextMotion()))
    let window = try #require(controller.window)
    defer { window.close() }
    let colour: [UInt8] = [90, 30, 190, 255]
    let image = recipeTextImage(width: 3, height: 2, pixels: Array(repeating: colour, count: 6).flatMap { $0 })
    let pipeline = RecipeTextPipeline(image: image), leases = RecipeTextLeases()
    let url = URL(fileURLWithPath: "/tmp/issue1050-encode.png")
    controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: leases, pipeline: pipeline)
    }
    for _ in 0..<200 {
        if controller.session.imageLoader.phase == .settled { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let board = NSPasteboard(name: .init("mado.issue1050.encode.\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    controller.recogniseTextAdapter.pasteboard = board
    let payload = RecipeTextPayload()
    controller.recogniseTextAdapter.recognise = { data, intent in
        await payload.record(data, intent: intent)
        return TextRecognitionResult(text: "fresh", characterCount: 5, engine: .onDevice, isEmpty: false)
    }

    let undoGate = RecipeTextGate()
    controller.recogniseTextAdapter.encodeImage = { image in
        await undoGate.wait()
        return try await ViewerRecogniseTextAdapter.sourceData(image: image)
    }
    controller.rotate(.right, actionName: "Rotate Right")
    await controller.canvas.waitForRecipeRenders()
    controller.recogniseText()
    for _ in 0..<200 {
        if await undoGate.entered { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await undoGate.entered)
    window.undoManager?.undo()
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe == .identity)
    await undoGate.release()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(await payload.data == nil)
    #expect(board.string(forType: .string) == nil)

    let redoGate = RecipeTextGate()
    controller.recogniseTextAdapter.encodeImage = { image in
        await redoGate.wait()
        return try await ViewerRecogniseTextAdapter.sourceData(image: image)
    }
    controller.recogniseText()
    for _ in 0..<200 {
        if await redoGate.entered { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await redoGate.entered)
    window.undoManager?.redo()
    await controller.canvas.waitForRecipeRenders()
    #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    await redoGate.release()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(await payload.data == nil)
    #expect(board.string(forType: .string) == nil)

    controller.recogniseTextAdapter.encodeImage = ViewerRecogniseTextAdapter.sourceData
    controller.recogniseText()
    await controller.recogniseTextAdapter.recognitionTask?.value
    #expect(await payload.data != nil)
    #expect(board.string(forType: .string) == "fresh")
}
