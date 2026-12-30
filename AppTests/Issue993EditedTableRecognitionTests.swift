import AppKit
import ImageIO
import UniformTypeIdentifiers
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

// #993: inspect the encoded image at the table service's actual HTTP boundary.
// The expected rows below are hand enumerated from the unrotated full source, not from EditRecipeRenderer.

private actor RecipeTablePipeline: ImagePipeline {
    enum FullBehavior: Equatable { case normal, undersized, failing }
    let full: CGImage
    let preview: CGImage
    let item = ItemID.ephemeral(UUID())
    let revision = FileRevision(byteCount: 2, modificationDate: nil)
    private(set) var requestedMaximumPixelSizes: [Int] = []
    private(set) var fullReadEntries = 0
    private var holdFull = false
    private var fullGate: CheckedContinuation<Void, Never>?
    private var fullBehavior: FullBehavior = .normal

    init(full: CGImage, preview: CGImage) {
        self.full = full
        self.preview = preview
    }

    func request(for fileURL: URL, maximumPixelSize: Int) -> ImageDecodeRequest {
        ImageDecodeRequest(fileURL: fileURL, maximumPixelSize: maximumPixelSize,
            renderKey: RenderKey(itemID: item, revision: revision, maximumPixelSize: maximumPixelSize))
    }

    func holdFullDecode() { holdFull = true }
    func setFullBehavior(_ behavior: FullBehavior) { fullBehavior = behavior }
    func releaseFullDecode() {
        holdFull = false
        fullGate?.resume()
        fullGate = nil
    }

    func image(for request: ImageDecodeRequest) async throws -> DecodedImage {
        requestedMaximumPixelSizes.append(request.maximumPixelSize)
        if request.maximumPixelSize >= full.width {
            fullReadEntries += 1
            if holdFull { await withCheckedContinuation { fullGate = $0 } }
            if fullBehavior == .failing { throw RecipeTableRenderError.forced }
        }
        let requestedFull = request.maximumPixelSize >= full.width
        let pixels = requestedFull && fullBehavior == .normal ? full : preview
        return DecodedImage(image: pixels,
            sourcePixelSize: CGSize(width: full.width, height: full.height),
            formatIdentifier: "public.png", revision: revision, itemID: item)
    }
}

private enum RecipeTableRenderError: Error { case forced }

private func recipeTableImage(width: Int, height: Int, pixels: [UInt8]) throws -> CGImage {
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func recipeTableBytes(_ image: CGImage) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

private func recipeTableColourRows(_ image: CGImage) throws -> [String] {
    let bytes = try recipeTableBytes(image)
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
func issue993CutoutSendsOnlyJoinedFullPixelsToTransportAndPanel() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    var bytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<4 {
        bytes.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 4, height: 6, pixels: bytes)
    let preview = try recipeTableImage(width: 2, height: 3,
        pixels: Array(repeating: [UInt8(90), 10, 20, 255], count: 6).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: full, preview: preview)
    let url = URL(fileURLWithPath: "/tmp/issue993-cutout.png")
    rig.controller.session.openImage(url, maximumPixelSize: 2) {
        try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
    }
    try await rig.waitUntil("cutout preview is settled") {
        rig.controller.session.imageLoader.phase == .settled
            && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
    }
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 4, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    _ = try rig.controller.session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6,
                                              undoManager: rig.window.undoManager, actionName: "Cut-out")
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.adapter.canStart)
    rig.adapter.start()
    try await rig.waitUntil("joined table reaches transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var kept: [UInt8] = []
    for y in [0, 1, 4, 5] { for x in 0..<4 {
        kept.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    #expect(sent.width == 4 && sent.height == 4)
    #expect(try recipeTableBytes(sent) == kept)
    let panelImage = try #require(rig.adapter.panel?.sourceImageView.image)
    let panelSource = try #require(panelImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(try recipeTableBytes(panelSource) == kept)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993CutoutThenCropSendsOnlyRetainedFullPixels() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    var bytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<4 {
        bytes.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 4, height: 6, pixels: bytes)
    let pipeline = RecipeTablePipeline(full: full, preview: full)
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-cutout-crop.png"), pipeline: pipeline, item: pipeline.item)
    _ = try rig.controller.session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6,
                                              undoManager: rig.window.undoManager, actionName: "Cut-out")
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.session.beginCrop(sourceWidth: 4, sourceHeight: 6))
    #expect(rig.controller.session.setPendingCrop(fromX: 1, fromY: 1, toX: 3, toY: 3))
    #expect(rig.controller.session.confirmCrop(undoManager: rig.window.undoManager))
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    rig.adapter.start()
    try await rig.waitUntil("cropped joined table reaches transport") { await rig.transport.count == 1 }
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    var expected: [UInt8] = []
    for y in [1, 4] { for x in 1...2 {
        expected.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    #expect(sent.width == 2 && sent.height == 2)
    #expect(try recipeTableBytes(sent) == expected)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993SizeGuardJudgesRenderedCropNotLargeSource() async throws {
    let width = 8_193
    var bytes: [UInt8] = []
    for y in 0..<2 { for x in 0..<width {
        bytes.append(contentsOf: [UInt8(x % 251), UInt8(30 + y * 20), 40, 255])
    } }
    let full = try recipeTableImage(width: width, height: 2, pixels: bytes)
    let cropped = try Rig874F()
    defer { cropped.close() }
    let cropPipeline = RecipeTablePipeline(full: full, preview: full)
    try await cropped.open(URL(fileURLWithPath: "/tmp/issue993-size-crop.png"), pipeline: cropPipeline,
                           item: cropPipeline.item)
    #expect(cropped.controller.session.beginCrop(sourceWidth: width, sourceHeight: 2))
    #expect(cropped.controller.session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    #expect(cropped.controller.session.confirmCrop(undoManager: cropped.window.undoManager))
    cropped.controller.canvas.refreshEditRecipe()
    await cropped.controller.canvas.waitForRecipeRenders()
    cropped.adapter.start()
    try await cropped.waitUntil("small rendered crop reaches transport") { await cropped.transport.count == 1 }
    let (_, data) = try #require(await cropped.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(sent.width == 3 && sent.height == 2)

    let large = try Rig874F()
    defer { large.close() }
    let largePipeline = RecipeTablePipeline(full: full, preview: full)
    try await large.open(URL(fileURLWithPath: "/tmp/issue993-size-large.png"), pipeline: largePipeline,
                         item: largePipeline.item)
    large.controller.rotate(.right, actionName: "Rotate Right")
    await large.controller.canvas.waitForRecipeRenders()
    large.adapter.start()
    await large.adapter.runTask?.value
    #expect(await large.transport.count == 0)
    #expect(large.adapter.flow?.state == .notSent(.imageTooLarge))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableAllEightOrientationsSendLiteralCommittedPixels() async throws {
    let pixels: [UInt8] = [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ]
    let image = try recipeTableImage(width: 3, height: 2, pixels: pixels)
    // Independently enumerated source rows ABC / DEF. The first four are turns;
    // the second four mirror left-to-right before the same turns.
    let expected: [[[String]]] = [
        [["ABC", "DEF"], ["DA", "EB", "FC"], ["FED", "CBA"], ["CF", "BE", "AD"]],
        [["CBA", "FED"], ["FC", "EB", "DA"], ["DEF", "ABC"], ["AD", "BE", "CF"]],
    ]
    for mirrored in [false, true] {
        for turns in 0..<4 {
            let rig = try Rig874F()
            defer { rig.close() }
            let pipeline = RecipeTablePipeline(full: image, preview: image)
            let url = URL(fileURLWithPath: "/tmp/issue1050-table-orientation-\(mirrored)-\(turns).png")
            try await rig.open(url, pipeline: pipeline, item: pipeline.item)
            if mirrored { rig.controller.flip(.horizontal, actionName: "Flip Horizontal") }
            for _ in 0..<turns { rig.controller.rotate(.right, actionName: "Rotate Right") }
            await rig.controller.canvas.waitForRecipeRenders()
            #expect(rig.controller.session.editRecipe.orientation == Orientation(
                quarterTurns: turns, isMirrored: mirrored))
            #expect(rig.adapter.canStart)
            rig.adapter.start()
            try await rig.waitUntil("orientation \(mirrored)/\(turns) transport") {
                await rig.transport.count == 1
            }
            try await rig.settle()
            let (_, data) = try #require(await rig.transport.lastImage())
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(try recipeTableColourRows(sent) == expected[mirrored ? 1 : 0][turns],
                "actual table PNG must have the literal rows for orientation \(mirrored)/\(turns)")
            #expect(sent.width == (turns.isMultiple(of: 2) ? 3 : 2))
            #expect(sent.height == (turns.isMultiple(of: 2) ? 2 : 3))
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableRejectsNewActionDuringFailedRenderThenAdmitsRecoveredFrame() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    let url = URL(fileURLWithPath: "/tmp/issue1050-table-failed-render.png")
    try await rig.open(url, pipeline: pipeline, item: pipeline.item)
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.canvas.renderRecipe = { _, _ in throw RecipeTableRenderError.forced }
    rig.controller.rotate(.right, actionName: "Rotate Right")
    #expect(!rig.adapter.canStart, "pending render cannot authorize an old frame")
    rig.adapter.start()
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.canvas.backdropFrame.image != nil, "display fallback remains visible")
    #expect(!rig.adapter.canStart, "failed render cannot authorize an old frame")
    rig.adapter.start()
    #expect(await rig.transport.count == 0)
    #expect(rig.controller.session.imageLoader.presented?.key == key)
    #expect(rig.controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))

    rig.controller.canvas.renderRecipe = EditRecipeRenderer.render
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.adapter.canStart, "a successful current frame admits a new explicit action")
    rig.adapter.start()
    try await rig.waitUntil("recovered table transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(try recipeTableColourRows(sent) == ["DA", "EB", "FC"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableRecipeChangeDuringHeldFullReadSendsNoOldPixelsThenFreshActionSendsNewPixels() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    var fullBytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<8 {
        fullBytes.append(contentsOf: [UInt8(10 + 20 * x), UInt8(15 + 30 * y), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 8, height: 6, pixels: fullBytes)
    let preview = try recipeTableImage(width: 4, height: 3,
        pixels: Array(repeating: [UInt8(200), 10, 200, 255], count: 12).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: full, preview: preview)
    let url = URL(fileURLWithPath: "/tmp/issue1050-table-held-read.png")
    rig.controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
    }
    try await rig.waitUntil("held-read preview is settled") {
        rig.controller.session.imageLoader.phase == .settled
            && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
    }
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.adapter.canStart)
    await pipeline.holdFullDecode()
    let entriesBefore = await pipeline.fullReadEntries
    rig.adapter.start()
    try await rig.waitUntil("recognition full read entered") {
        await pipeline.fullReadEntries == entriesBefore + 1
    }
    #expect(await rig.transport.count == 0)

    rig.controller.flip(.horizontal, actionName: "Flip Horizontal")
    await rig.controller.canvas.waitForRecipeRenders()
    await pipeline.releaseFullDecode()
    try await rig.settle()
    #expect(await rig.transport.count == 0, "retired preparation must not reach HTTP transport")
    #expect(rig.adapter.panel == nil)
    #expect(rig.board.string(forType: .string) == "before")

    #expect(rig.adapter.canStart)
    rig.adapter.start()
    try await rig.waitUntil("fresh edited table transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(sent.width == 6 && sent.height == 8)
    // The new right-turn-then-screen-horizontal-flip is source mirror + three clockwise turns.
    #expect(Array(try recipeTableBytes(sent).prefix(12)) == [
        10, 15, 0, 255, 10, 45, 1, 255, 10, 75, 2, 255,
    ])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableFlipAndReversionDuringServiceKeyReadSendsNoStalePayload() async throws {
    let keys = Keys874F(holdSecondRead: true)
    let rig = try Rig874F(keys: keys)
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    let url = URL(fileURLWithPath: "/tmp/issue1050-table-service-readiness.png")
    try await rig.open(url, pipeline: pipeline, item: pipeline.item)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    let captured = try #require(rig.controller.canvas.currentRecognitionInput)
    rig.adapter.start()
    try await rig.waitUntil("service credential read is held after image encoding") { await keys.holding }
    #expect(await rig.transport.count == 0)

    rig.controller.flip(.horizontal, actionName: "Flip Horizontal")
    await rig.controller.canvas.waitForRecipeRenders()
    rig.controller.flip(.horizontal, actionName: "Flip Horizontal")
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.session.editRecipe == captured.recipe, "recipe value reverted")
    #expect(!rig.controller.canvas.recognitionInputIsCurrent(captured), "committed version changed")
    await keys.open()
    try await rig.settle()
    #expect(await rig.transport.count == 0, "the old run cannot cross the actual HTTP boundary")
    #expect(rig.adapter.panel == nil)
    #expect(rig.board.string(forType: .string) == "before")

    // A fresh explicit action captures the now-current version; the prior held run cannot authorize it.
    let settings = Settings874F(options874F(consent: true))
    let freshKeys = Keys874F()
    let transport = rig.transport
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: settings, credentials: freshKeys, transport: transport, clipboard: clipboard,
            recordConsent: { _ in }, report: { _ in }, onChange: onChange)
    }
    #expect(rig.adapter.canStart)
    rig.adapter.start()
    try await rig.waitUntil("fresh reverted recipe transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(try recipeTableColourRows(sent) == ["DA", "EB", "FC"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableReducedPreviewRightRotationOffsetCropSendsFullCommittedPixels() async throws {
    let rig = try Rig874F()
    defer { rig.close() }

    var fullBytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<8 {
        fullBytes.append(contentsOf: [UInt8(10 + 20 * x), UInt8(15 + 30 * y), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 8, height: 6, pixels: fullBytes)
    let preview = try recipeTableImage(width: 4, height: 3,
        pixels: Array(repeating: [UInt8(200), 10, 200, 255], count: 12).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: full, preview: preview)
    let url = URL(fileURLWithPath: "/tmp/issue1050-table-composed.png")
    rig.controller.session.openImage(url, maximumPixelSize: 4) {
        try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
    }
    try await rig.waitUntil("the preview is settled") {
        rig.controller.session.imageLoader.phase == .settled
            && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
    }
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    #expect(rig.controller.canvas.backdropFrame.image?.width == 4)

    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    #expect((try? rig.controller.canvas.beginInternalCrop()) == true)
    let transform = rig.controller.canvas.backdropFrame.transform
    #expect((try? rig.controller.canvas.selectInternalCrop(
        from: transform.imageToView(CGPoint(x: 2, y: 3)),
        to: transform.imageToView(CGPoint(x: 5, y: 5)))) == true)
    #expect((try? rig.controller.canvas.confirmInternalCrop(undoManager: rig.window.undoManager)) == true)
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.session.editRecipe.crop?.x == 2)
    #expect(rig.controller.session.editRecipe.crop?.y == 3)
    #expect(rig.controller.session.editRecipe.crop?.width == 3)
    #expect(rig.controller.session.editRecipe.crop?.height == 2)
    #expect(rig.adapter.canStart)

    let readsBefore = await pipeline.requestedMaximumPixelSizes
    rig.adapter.start()
    try await rig.waitUntil("table transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let readsAfter = await pipeline.requestedMaximumPixelSizes
    #expect(Array(readsAfter.dropFirst(readsBefore.count)) == [8],
        "table preparation must request the authoritative full source's exact longest side")
    let (mediaType, data) = try #require(await rig.transport.lastImage())
    #expect(mediaType == "image/png")
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let encoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(encoded.width == 3 && encoded.height == 2)
    // Raw full-source coordinates: (3,3),(3,2),(3,1) / (4,3),(4,2),(4,1).
    let expected: [UInt8] = [
        70, 105, 6, 255, 70, 75, 5, 255, 70, 45, 4, 255,
        90, 105, 7, 255, 90, 75, 6, 255, 90, 45, 5, 255,
    ]
    #expect(try recipeTableBytes(encoded) == expected)
    let panelImage = try #require(rig.adapter.panel?.sourceImageView.image)
    let panelSource = try #require(panelImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(panelSource.width == 3 && panelSource.height == 2)
    #expect(try recipeTableBytes(panelSource) == expected)
    #expect(rig.board.string(forType: .string) == "before", "result creation must not copy automatically")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableSecondFullSourceSizeUsesThirteenPixelBoundAndLiteralCrop() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    var fullBytes: [UInt8] = []
    for y in 0..<5 { for x in 0..<13 {
        fullBytes.append(contentsOf: [UInt8(10 + 10 * x), UInt8(20 + 20 * y), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 13, height: 5, pixels: fullBytes)
    let preview = try recipeTableImage(width: 6, height: 2,
        pixels: Array(repeating: [UInt8(230), 10, 230, 255], count: 12).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: full, preview: preview)
    let url = URL(fileURLWithPath: "/tmp/issue1050-table-thirteen.png")
    rig.controller.session.openImage(url, maximumPixelSize: 6) {
        try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
    }
    try await rig.waitUntil("thirteen-pixel preview is settled") {
        rig.controller.session.imageLoader.phase == .settled
            && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
    }
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 13, height: 5),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    #expect((try? rig.controller.canvas.beginInternalCrop()) == true)
    let transform = rig.controller.canvas.backdropFrame.transform
    #expect((try? rig.controller.canvas.selectInternalCrop(
        from: transform.imageToView(CGPoint(x: 1, y: 2)),
        to: transform.imageToView(CGPoint(x: 3, y: 4)))) == true)
    #expect((try? rig.controller.canvas.confirmInternalCrop(undoManager: rig.window.undoManager)) == true)
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.session.editRecipe.crop?.width == 2)
    #expect(rig.controller.session.editRecipe.crop?.height == 2)
    let readsBefore = await pipeline.requestedMaximumPixelSizes
    rig.adapter.start()
    try await rig.waitUntil("thirteen-pixel table transport") { await rig.transport.count == 1 }
    try await rig.settle()
    let readsAfter = await pipeline.requestedMaximumPixelSizes
    #expect(Array(readsAfter.dropFirst(readsBefore.count)) == [13])
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(sent.width == 2 && sent.height == 2)
    // Right-turn output (x=1..2,y=2..3) maps to raw (2..3,3..2), hand enumerated.
    #expect(try recipeTableBytes(sent) == [
        30, 80, 5, 255, 30, 60, 4, 255,
        40, 80, 6, 255, 40, 60, 5, 255,
    ])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue1050TableUnavailableOrUndersizedFullSourceRefusesBeforeTransportThenRetriesExplicitly() async throws {
    for behavior in [RecipeTablePipeline.FullBehavior.failing, .undersized] {
        let rig = try Rig874F()
        defer { rig.close() }
        var fullBytes: [UInt8] = []
        for y in 0..<6 { for x in 0..<8 {
            fullBytes.append(contentsOf: [UInt8(10 + 20 * x), UInt8(15 + 30 * y), UInt8(x + y), 255])
        } }
        let full = try recipeTableImage(width: 8, height: 6, pixels: fullBytes)
        let preview = try recipeTableImage(width: 4, height: 3,
            pixels: Array(repeating: [UInt8(200), 10, 200, 255], count: 12).flatMap { $0 })
        let pipeline = RecipeTablePipeline(full: full, preview: preview)
        let url = URL(fileURLWithPath: "/tmp/issue1050-table-quality-\(behavior).png")
        rig.controller.session.openImage(url, maximumPixelSize: 4) {
            try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
        }
        try await rig.waitUntil("quality preview is settled") {
            rig.controller.session.imageLoader.phase == .settled
                && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
        }
        let key = try #require(rig.controller.session.imageLoader.presented?.key)
        rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 8, height: 6),
            formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
        rig.controller.rotate(.right, actionName: "Rotate Right")
        await rig.controller.canvas.waitForRecipeRenders()
        #expect(rig.adapter.canStart)
        await pipeline.setFullBehavior(behavior)
        rig.adapter.start()
        try await rig.settle()
        #expect(await rig.transport.count == 0, "\(behavior): no preview or raw fallback is uploaded")
        #expect(rig.adapter.panel == nil)
        #expect(rig.controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
        #expect(rig.window.undoManager?.canUndo == true)

        await pipeline.setFullBehavior(.normal)
        #expect(rig.adapter.canStart)
        rig.adapter.start()
        try await rig.waitUntil("later explicit quality retry") { await rig.transport.count == 1 }
        try await rig.settle()
        let (_, data) = try #require(await rig.transport.lastImage())
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(sent.width == 6 && sent.height == 8)
        #expect(Array(try recipeTableBytes(sent).prefix(12)) == [
            10, 165, 5, 255, 10, 135, 4, 255, 10, 105, 3, 255,
        ])
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993IdentityKeepsExistingJPEGPNGAndGIFFallbackRequestBytes() async throws {
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    for type in [UTType.jpeg, .png, .gif] {
        let raw = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(raw, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let file = raw as Data
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mado-993-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("identity.\(type.preferredFilenameExtension ?? "img")")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rig = try Rig874F()
        defer { rig.close() }
        rig.controller.session.openImage(url, maximumPixelSize: 64) {
            try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: ImageIOPipeline())
        }
        try await rig.waitUntil("identity \(type.identifier) is shown") {
            rig.controller.session.imageLoader.phase == .settled
                && rig.controller.canvas.currentRecognitionInput != nil
        }
        let shown = try #require(rig.controller.canvas.currentRecognitionInput?.image)
        rig.adapter.start()
        try await rig.waitUntil("identity \(type.identifier) reaches transport") { await rig.transport.count == 1 }
        let (mediaType, sent) = try #require(await rig.transport.lastImage())
        if type == .gif {
            #expect(mediaType == "image/png")
            #expect(sent == (try await ViewerRecogniseTextAdapter.sourceData(image: shown)))
        } else {
            #expect(mediaType == (type == .jpeg ? "image/jpeg" : "image/png"))
            #expect(sent == TableRecognitionSource.payload(from: file))
        }
    }
}

private actor LocalText993: OnDeviceTextRecognitionProviding {
    private(set) var received: Data?
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String {
        received = image
        return "joined"
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993TextOnlyFromEditedTableReusesTheUploadedRender() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    var bytes: [UInt8] = []
    for y in 0..<6 { for x in 0..<4 {
        bytes.append(contentsOf: [UInt8(20 + x * 25), UInt8(30 + y * 20), UInt8(x + y), 255])
    } }
    let full = try recipeTableImage(width: 4, height: 6, pixels: bytes)
    let preview = try recipeTableImage(width: 2, height: 3,
        pixels: Array(repeating: [UInt8(90), 10, 20, 255], count: 6).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: full, preview: preview)
    let url = URL(fileURLWithPath: "/tmp/issue993-text-only.png")
    rig.controller.session.openImage(url, maximumPixelSize: 2) {
        try await AccessImageSource.open(.fileGrant(url), access: Leases874F(), pipeline: pipeline)
    }
    try await rig.waitUntil("text-only preview settled") {
        rig.controller.session.imageLoader.phase == .settled
            && rig.controller.session.imageLoader.presented?.key.itemID == pipeline.item
    }
    let key = try #require(rig.controller.session.imageLoader.presented?.key)
    rig.controller.installImage(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 4, height: 6),
        formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID), fileURL: url)
    _ = try rig.controller.session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6,
                                              undoManager: rig.window.undoManager, actionName: "Cut-out")
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    rig.adapter.start()
    try await rig.waitUntil("edited result panel") { rig.adapter.panel != nil }
    let (_, tableData) = try #require(await rig.transport.lastImage())
    let readsAfterTable = await pipeline.fullReadEntries
    let local = LocalText993()
    let textAdapter = rig.controller.recogniseTextAdapter
    textAdapter.pasteboard = rig.board
    textAdapter.makeOnDeviceService = { TextRecognitionService(onDevice: local) }
    let panel = try #require(rig.adapter.panel)
    #expect(panel.canRecogniseTextOnly())
    panel.onRecogniseTextOnly()
    await textAdapter.recognitionTask?.value
    let localData = try #require(await local.received)
    let tableSource = try #require(CGImageSourceCreateWithData(tableData as CFData, nil))
    let tablePixels = try #require(CGImageSourceCreateImageAtIndex(tableSource, 0, nil))
    let localSource = try #require(CGImageSourceCreateWithData(localData as CFData, nil))
    let localPixels = try #require(CGImageSourceCreateImageAtIndex(localSource, 0, nil))
    #expect(try recipeTableBytes(localPixels) == recipeTableBytes(tablePixels))
    #expect(await pipeline.fullReadEntries == readsAfterTable,
        "local action consumes the table run's render rather than reading the source again")
    #expect(await rig.transport.count == 1, "local action makes no new cloud request")
}

private actor PreparationGate993 {
    private var waiter: CheckedContinuation<Void, Never>?
    var holding: Bool { waiter != nil }
    func pause() async { await withCheckedContinuation { waiter = $0 } }
    func open() { waiter?.resume(); waiter = nil }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993EditedUploadRenderFailureSendsNothing() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-render-failure.png"), pipeline: pipeline,
                       item: pipeline.item)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    rig.adapter.renderEditedImage = { _, _ in throw RecipeTableRenderError.forced }
    rig.adapter.start()
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 0)
    #expect(rig.adapter.flow?.state == .notSent(.unsupportedImage))
    #expect(rig.adapter.panel == nil)
    #expect(rig.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["render", "encode"])
func issue993RecipeChangeDuringHeldEditedPreparationSendsNothing(_ stage: String) async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-held-\(stage).png"), pipeline: pipeline,
                       item: pipeline.item)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    let gate = PreparationGate993()
    if stage == "render" {
        rig.adapter.renderEditedImage = { image, recipe in
            await gate.pause()
            return try await ViewerRecogniseTextAdapter.renderedSource(image: image, recipe: recipe)
        }
    } else {
        rig.adapter.encodeEditedImage = { image in
            await gate.pause()
            return try await ViewerRecogniseTextAdapter.sourceData(image: image)
        }
    }
    rig.adapter.start()
    try await rig.waitUntil("\(stage) preparation holds") { await gate.holding }
    #expect(await rig.transport.count == 0)
    rig.controller.flip(.horizontal, actionName: "Flip Horizontal")
    await rig.controller.canvas.waitForRecipeRenders()
    await gate.open()
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 0)
    #expect(rig.adapter.panel == nil)
    #expect(rig.board.string(forType: .string) == "before")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993RecipeChangeWhileConsentIsHeldSendsNothing() async throws {
    let rig = try Rig874F(options: options874F(consent: false))
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 255, 0, 255, 255, 0, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-consent.png"), pipeline: pipeline, item: pipeline.item)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    rig.adapter.start()
    try await rig.waitUntil("consent held") { rig.answerConsent != nil }
    rig.controller.flip(.horizontal, actionName: "Flip Horizontal")
    await rig.controller.canvas.waitForRecipeRenders()
    rig.answerConsent?(true)
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 0)
    #expect(rig.adapter.panel == nil)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993ViewportChangeWhileEditedRenderIsHeldKeepsOneRun() async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    let image = try recipeTableImage(width: 3, height: 2, pixels: [
        255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
        255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255,
    ])
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-viewport.png"), pipeline: pipeline,
                       item: pipeline.item)
    rig.controller.rotate(.right, actionName: "Rotate Right")
    await rig.controller.canvas.waitForRecipeRenders()
    let gate = PreparationGate993()
    rig.adapter.renderEditedImage = { image, recipe in
        await gate.pause()
        return try await ViewerRecogniseTextAdapter.renderedSource(image: image, recipe: recipe)
    }
    rig.adapter.start()
    try await rig.waitUntil("viewport render holds") { await gate.holding }
    let fullReads = await pipeline.fullReadEntries
    #expect(rig.controller.canvas.apply(.zoomIn, from: .button) != nil)
    rig.window.setContentSize(NSSize(width: 900, height: 700))
    await gate.open()
    try await rig.waitUntil("viewport run reaches transport") { await rig.transport.count == 1 }
    await rig.adapter.runTask?.value
    try await rig.waitUntil("viewport result panel") { rig.adapter.panel != nil }
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(try recipeTableColourRows(sent) == ["DA", "EB", "FC"])
    #expect(await pipeline.fullReadEntries == fullReads)
    #expect(await rig.transport.count == 1)
}

private actor ModeKeys993Fix1: TableRecognitionCredentialStore {
    private let holdFirst: Bool
    private var reads = 0
    private var gate: CheckedContinuation<Void, Never>?
    init(holdFirst: Bool) { self.holdFirst = holdFirst }
    var holding: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }
    func accessKey(for endpoint: TableRecognitionEndpoint) async -> String? {
        reads += 1
        if holdFirst && reads == 1 { await withCheckedContinuation { gate = $0 } }
        return "test-key"
    }
}

@MainActor private func cropOnly993Fix1(_ rig: Rig874F, pipeline: RecipeTablePipeline,
                                         image: CGImage, name: String) async throws {
    try await rig.open(URL(fileURLWithPath: "/tmp/issue993-fix1-\(name).png"),
        pipeline: pipeline, item: pipeline.item)
    #expect(rig.controller.session.beginCrop(sourceWidth: image.width, sourceHeight: image.height))
    #expect(rig.controller.session.setPendingCrop(fromX: 0, fromY: 0,
        toX: image.width - 2, toY: image.height - 1))
    #expect(rig.controller.session.confirmCrop(undoManager: rig.window.undoManager))
    rig.controller.canvas.refreshEditRecipe()
    await rig.controller.canvas.waitForRecipeRenders()
    #expect(rig.controller.session.editRecipe.crop != nil)
    #expect(rig.adapter.canStart)
}

@MainActor private func roundTripAnnotate993Fix1(_ rig: Rig874F) {
    rig.controller.session.enterAnnotateMode()
    #expect(rig.controller.session.isAnnotating)
    #expect(rig.controller.session.requestLeaveAnnotateMode(.escape) == .proceed)
    #expect(!rig.controller.session.isAnnotating)
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["readiness", "full", "consent"])
func issue993Fix1CropOnlyModeRoundTripRetiresPendingRun(_ stage: String) async throws {
    let keys = ModeKeys993Fix1(holdFirst: stage == "readiness")
    let rig = try Rig874F(options: options874F(consent: stage != "consent"))
    defer { rig.close() }
    let initialSettings = Settings874F(options874F(consent: stage != "consent"))
    let initialTransport = rig.transport
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: initialSettings, credentials: keys, transport: initialTransport,
            clipboard: clipboard, recordConsent: { _ in }, report: { _ in }, onChange: onChange)
    }
    let image = try recipeTableImage(width: 8, height: 6,
        pixels: Array(repeating: [UInt8(255), 0, 0, 255], count: 48).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await cropOnly993Fix1(rig, pipeline: pipeline, image: image, name: stage)
    if stage == "full" { await pipeline.holdFullDecode() }
    rig.adapter.start()
    switch stage {
    case "readiness":
        try await rig.waitUntil("first credential read holds") { await keys.holding }
    case "full":
        try await rig.waitUntil("full source read holds") { await pipeline.fullReadEntries >= 2 }
    default:
        try await rig.waitUntil("consent holds") { rig.answerConsent != nil }
    }
    let staleInput = try #require(rig.controller.canvas.currentRecognitionInput)
    let answer = rig.answerConsent
    roundTripAnnotate993Fix1(rig)
    #expect(!rig.controller.canvas.recognitionInputIsCurrent(staleInput),
        "even a mode round trip must retire the accepted content version")
    if stage == "readiness" { await keys.release() }
    if stage == "full" { await pipeline.releaseFullDecode() }
    if stage == "consent" { answer?(true) }
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 0)
    #expect(rig.adapter.panel == nil)

    let freshSettings = Settings874F(options874F(consent: true))
    let transport = rig.transport
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: freshSettings, credentials: ModeKeys993Fix1(holdFirst: false),
            transport: transport, clipboard: clipboard, recordConsent: { _ in }, report: { _ in },
            onChange: onChange)
    }
    #expect(rig.adapter.canStart)
    rig.adapter.start()
    try await rig.waitUntil("fresh Crop-only request") { await rig.transport.count == 1 }
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 1)
    #expect(rig.adapter.panel != nil)
    let finishedPanel = try #require(rig.adapter.panel)
    roundTripAnnotate993Fix1(rig)
    #expect(rig.adapter.panel === finishedPanel, "a completed result remains with its own image")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue993Fix1OpeningAndCancellingCropRetiresPendingRun() async throws {
    let keys = ModeKeys993Fix1(holdFirst: true)
    let rig = try Rig874F()
    defer { rig.close() }
    let settings = Settings874F(options874F(consent: true))
    let transport = rig.transport
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: settings, credentials: keys, transport: transport,
            clipboard: clipboard, recordConsent: { _ in }, report: { _ in }, onChange: onChange)
    }
    let image = try recipeTableImage(width: 8, height: 6,
        pixels: Array(repeating: [UInt8(255), 0, 0, 255], count: 48).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await cropOnly993Fix1(rig, pipeline: pipeline, image: image, name: "crop-draft")
    let accepted = try #require(rig.controller.canvas.currentRecognitionInput)
    rig.adapter.start()
    try await rig.waitUntil("first read holds before crop draft") { await keys.holding }
    #expect(try rig.controller.canvas.beginInternalCrop())
    try rig.controller.canvas.cancelInternalCrop()
    #expect(!rig.controller.canvas.recognitionInputIsCurrent(accepted))
    await keys.release()
    await rig.adapter.runTask?.value
    #expect(await rig.transport.count == 0)
    #expect(rig.adapter.panel == nil)
}

@MainActor private func moveViewport993Fix1(_ rig: Rig874F) throws {
    let canvas = rig.controller.canvas
    canvas.setFrameSize(NSSize(width: 3, height: 2))
    for _ in 0..<6 { #expect(canvas.apply(.zoomIn, from: .button) != nil) }
    let center = canvas.backdropFrame.transform.imageToView(CGPoint(x: 3, y: 2.5))
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: rig.window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let originBefore = canvas.backdropFrame.transform.origin
    canvas.mouseDown(with: try event(.leftMouseDown, center))
    canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: center.x + 30, y: center.y + 20)))
    canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: center.x + 30, y: center.y + 20)))
    #expect(canvas.backdropFrame.transform.origin != originBefore, "the synthetic drag must really pan")
    // A test window cannot choose another display's backing scale. This invokes the same view callback.
    canvas.viewDidChangeBackingProperties()
}

@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["full", "encode"])
func issue993Fix1PanAndBackingCallbackKeepHeldEditedRun(_ stage: String) async throws {
    let rig = try Rig874F()
    defer { rig.close() }
    let image = try recipeTableImage(width: 8, height: 6,
        pixels: Array(repeating: [UInt8(255), 0, 0, 255], count: 48).flatMap { $0 })
    let pipeline = RecipeTablePipeline(full: image, preview: image)
    try await cropOnly993Fix1(rig, pipeline: pipeline, image: image, name: "viewport-\(stage)")
    let gate = PreparationGate993()
    if stage == "full" { await pipeline.holdFullDecode() }
    else {
        rig.adapter.encodeEditedImage = { image in
            await gate.pause()
            return try await ViewerRecogniseTextAdapter.sourceData(image: image)
        }
    }
    rig.adapter.start()
    if stage == "full" {
        try await rig.waitUntil("held full read") { await pipeline.fullReadEntries >= 2 }
    } else {
        try await rig.waitUntil("held encode") { await gate.holding }
    }
    let accepted = try #require(rig.controller.canvas.currentRecognitionInput)
    try moveViewport993Fix1(rig)
    #expect(rig.controller.canvas.recognitionInputIsCurrent(accepted))
    if stage == "full" { await pipeline.releaseFullDecode() }
    else { await gate.open() }
    try await rig.waitUntil("viewport request reaches transport") { await rig.transport.count == 1 }
    await rig.adapter.runTask?.value
    let (_, data) = try #require(await rig.transport.lastImage())
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let sent = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(sent.width == 6 && sent.height == 5)
    #expect(try recipeTableColourRows(sent) == Array(repeating: "AAAAAA", count: 5))
    #expect(await rig.transport.count == 1)
    #expect(rig.adapter.panel != nil)
    if case .result(let result) = rig.adapter.flow?.state {
        #expect(result.table.rows == [["A", "B"], ["1", "2"]])
    } else {
        Issue.record("viewport changes lost the recognised table result")
    }
}
