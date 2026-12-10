import AppKit
import os
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

// #1048 (P5-03 T1, EDIT-01): the canvas shows the delivered image through the Session's EditRecipe, with the same
// transform an export uses; Annotate Mode sees the image as decoded.

/// Six opaque colours in a 3 × 2 fixture, top row first ("ABC" over "DEF"), so every quarter turn looks different.
private let swatches: [Character: [UInt8]] = [
    "A": [255, 0, 0, 255], "B": [0, 255, 0, 255], "C": [0, 0, 255, 255],
    "D": [255, 255, 0, 255], "E": [0, 255, 255, 255], "F": [255, 0, 255, 255],
]
private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let source = ["ABC",
                      "DEF"]

private func fixture(_ rows: [String]) -> CGImage {
    let width = rows[0].count, height = rows.count
    let bytes = rows.flatMap { row in row.flatMap { swatches[$0]! } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// The image read back as rows of swatch letters, top row first; "?" for a pixel that is no swatch.
private func rows(_ image: CGImage?) -> [String] {
    guard let image else { return [] }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let i = (y * image.width + x) * 4
            let pixel = Array(bytes[i..<i + 4])
            return swatches.first { $0.value == pixel }?.key ?? "?"
        })
    }
}

@MainActor private func showingCanvas() -> (CanvasView, ViewerSession) {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: 300, height: 200), session: session)
    canvas.install(DecodedImage(image: fixture(source), sourcePixelSize: CGSize(width: 3, height: 2),
                                formatIdentifier: "public.png"))
    return (canvas, session)
}

@MainActor private func setRecipe(_ session: ViewerSession, quarterTurns: Int) {
    session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation,
                                              recipe: EditRecipe(orientation: Orientation(quarterTurns: quarterTurns)))
}

private enum Unrenderable: Error { case noBitmap }

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasShowsTheImageThroughTheRecipe() async {
    let (canvas, session) = showingCanvas()
    #expect(canvas.formatIdentifier == "public.png")
    #expect(rows(canvas.backdropFrame.image) == source)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))

    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == ["DA",
                                                 "EB",
                                                 "FC"])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 2, height: 3), "a quarter turn swaps the shown size")

    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == ["FED",
                                                 "CBA"])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasAnnotateModeSeesTheImageAsDecoded() async {
    let (canvas, session) = showingCanvas()
    setRecipe(session, quarterTurns: 1)
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: nil)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == source)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasUnrenderableRecipeShowsTheDecodedImage() async {
    let (canvas, session) = showingCanvas()
    canvas.renderRecipe = { _, _ in throw Unrenderable.noBitmap }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == source, "the decoded image, never a blank canvas")
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2), "the size matches what is shown")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasForgetsTheImageWhenAnotherOpensOrFails() async {
    let (canvas, session) = showingCanvas()
    canvas.beginOpening()
    #expect(canvas.formatIdentifier == nil)
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(canvas.backdropFrame.image == nil, "nothing delivered, nothing to show again")

    canvas.install(DecodedImage(image: fixture(source), sourcePixelSize: CGSize(width: 3, height: 2),
                                formatIdentifier: "com.compuserve.gif"))
    #expect(canvas.formatIdentifier == "com.compuserve.gif")
    canvas.showFailure()
    #expect(canvas.formatIdentifier == nil)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(canvas.backdropFrame.image == nil)
}

// #1048 fix1 (gpt M1 / opus L2): the recipe is drawn off the main actor; only the newest request for the image shown
// now is installed, and a recipe that cannot be drawn shows the image as decoded and is reported.

/// Holds each recipe render until the test releases it, so completions can arrive in any order.
@MainActor private final class RenderGate {
    private var waiting: [CheckedContinuation<Void, Never>?] = []
    private var releasesFuture = false
    var count: Int { waiting.count }
    func wait() async {
        await withCheckedContinuation {
            waiting.append(releasesFuture ? nil : $0)
            if releasesFuture { $0.resume() }
        }
    }
    func release(_ index: Int) {
        waiting[index]?.resume()
        waiting[index] = nil
    }
    func releaseAll() {
        releasesFuture = true
        for index in waiting.indices { release(index) }
    }
}

@MainActor private func gated(_ canvas: CanvasView, cancellation: OSAllocatedUnfairLock<[Bool]>? = nil) -> RenderGate {
    let gate = RenderGate()
    canvas.recipeRenderExecutor = { work in
        await gate.wait()
        cancellation?.withLock { $0.append(Task.isCancelled) }
        return try work()
    }
    return gate
}

/// Waits (at most five seconds) for `condition`; a render that never reaches the executor fails here, not by timeout.
@MainActor private func eventually(_ what: Comment, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(condition(), what)
}

/// Waits for `condition` with no wall-clock deadline; the test's time limit bounds it. In the full parallel package run
/// the main actor can be busy for tens of seconds, so `eventually`'s five seconds ran out before a render reached the
/// gate (owner-gates i1048-fix1-8b7a949); `eventually` then only confirms.
@MainActor private func whenever(_ condition: () -> Bool) async throws {
    while !condition() { try await Task.sleep(for: .milliseconds(10)) }
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048Fix1RenderRunsOffTheMainActor() async {
    let (canvas, session) = showingCanvas()
    let onMain = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    canvas.renderRecipe = { image, recipe in
        onMain.withLock { $0.append(Thread.isMainThread) }
        return try EditRecipeRenderer.render(image, recipe: recipe)
    }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(onMain.withLock { $0 } == [false], "the transform ran once, off the main thread")
    #expect(rows(canvas.backdropFrame.image) == ["DA",
                                                 "EB",
                                                 "FC"])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 2, height: 3))
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048Fix1RenderStaleResultNeverInstalls() async throws {
    let (canvas, session) = showingCanvas()
    var published: [[String]] = []
    canvas.onBackdropChange = { published.append(rows($0.image)) }
    let gate = gated(canvas)
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    // The first render occupies the only slot. The newer recipe waits until it drains.
    try await whenever { gate.count == 1 }
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    #expect(gate.count == 1)
    #expect(rows(canvas.backdropFrame.image) == source, "the shown image stays until a render returns")

    gate.release(0)
    try await whenever { gate.count == 2 }
    gate.release(1)
    try await whenever { rows(canvas.backdropFrame.image) == ["FED", "CBA"] }
    try await eventually("the newer recipe is shown") { rows(canvas.backdropFrame.image) == ["FED", "CBA"] }
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == ["FED",
                                                 "CBA"], "the newer recipe wins")
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
    #expect(!published.contains(["DA", "EB", "FC"]), "the stale quarter turn was never shown")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070BurstAdmitsOnlyLatestPendingImageAndRecipe() async throws {
    let (canvas, session) = showingCanvas()
    let gate = gated(canvas)
    defer { gate.releaseAll() }
    let rendered = OSAllocatedUnfairLock<[Int]>(initialState: [])
    canvas.renderRecipe = { image, recipe in
        rendered.withLock { $0.append(recipe.orientation.quarterTurns) }
        return try EditRecipeRenderer.render(image, recipe: recipe)
    }
    var published: [[String]] = []
    canvas.onBackdropChange = { published.append(rows($0.image)) }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 1 }

    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    setRecipe(session, quarterTurns: 3)
    canvas.refreshEditRecipe()
    canvas.install(DecodedImage(image: fixture(["FED", "CBA"]), sourcePixelSize: CGSize(width: 3, height: 2),
                                formatIdentifier: "public.png"))
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    #expect(gate.count == 1, "the occupied canvas admits no second render")
    let waiterState = OSAllocatedUnfairLock<(started: Bool, finished: Bool)>(initialState: (false, false))
    let waiter = Task {
        waiterState.withLock { $0.started = true }
        await canvas.waitForRecipeRenders()
        waiterState.withLock { $0.finished = true }
    }
    try await whenever { waiterState.withLock { $0.started } }
    #expect(!waiterState.withLock { $0.finished })

    gate.release(0)
    try await whenever { gate.count >= 2 }
    try #require(gate.count == 2, "only the newest pending input reaches the executor")
    #expect(!waiterState.withLock { $0.finished }, "quiescence includes the pending render")
    gate.release(1)
    gate.releaseAll()
    await waiter.value
    #expect(waiterState.withLock { $0.finished })
    #expect(gate.count == 2)
    #expect(rendered.withLock { $0 } == [2], "superseded work stops before the expensive renderer")
    #expect(rows(canvas.backdropFrame.image) == source)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
    #expect(!published.contains(["DA", "EB", "FC"]), "the stale turn never appeared")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070CapacityIsPerCanvas() async throws {
    let (first, firstSession) = showingCanvas()
    let (second, secondSession) = showingCanvas()
    let firstGate = gated(first), secondGate = gated(second)
    defer { firstGate.releaseAll(); secondGate.releaseAll() }
    setRecipe(firstSession, quarterTurns: 1)
    setRecipe(secondSession, quarterTurns: 2)
    first.refreshEditRecipe()
    second.refreshEditRecipe()
    try await whenever { firstGate.count == 1 && secondGate.count == 1 }
    #expect(firstGate.count == 1 && secondGate.count == 1, "each Canvas has its own active slot")
    firstGate.release(0)
    secondGate.release(0)
    await first.waitForRecipeRenders()
    await second.waitForRecipeRenders()
    #expect(rows(first.backdropFrame.image) == ["DA", "EB", "FC"])
    #expect(rows(second.backdropFrame.image) == ["FED", "CBA"])
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070HeldRenderInvalidatesForFailureIdentityAndAnnotate() async throws {
    let (canvas, session) = showingCanvas()
    let cancelled = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let gate = gated(canvas, cancellation: cancelled)
    defer { gate.releaseAll() }
    var failures: [any Error] = []
    canvas.recipeRenderFailed = { failures.append($0) }

    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 1 }
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    canvas.showFailure()
    gate.release(0)
    await canvas.waitForRecipeRenders()
    #expect(gate.count == 1)
    #expect(canvas.backdropFrame.image == nil)

    canvas.install(DecodedImage(image: fixture(source), sourcePixelSize: CGSize(width: 3, height: 2),
                                formatIdentifier: "public.png"))
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 2 }
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    session.editRecipeState = nil
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == source)
    gate.release(1)
    await canvas.waitForRecipeRenders()
    #expect(gate.count == 2)

    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 3 }
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: nil)
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == source)
    gate.release(2)
    await canvas.waitForRecipeRenders()
    #expect(gate.count == 3)
    #expect(cancelled.withLock { $0 } == [true, true, true], "each active handle was cancelled")
    #expect(failures.isEmpty, "cancelled work never logs a stale failure")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070FailureFreesSlotWithoutReportingStaleFailure() async throws {
    let (canvas, session) = showingCanvas()
    let gate = gated(canvas)
    defer { gate.releaseAll() }
    var failures: [any Error] = []
    canvas.recipeRenderFailed = { failures.append($0) }
    canvas.renderRecipe = { _, _ in throw Unrenderable.noBitmap }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 1 }
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    #expect(gate.count == 1)
    gate.release(0)
    try await whenever { gate.count == 2 }
    #expect(failures.isEmpty)
    gate.release(1)
    await canvas.waitForRecipeRenders()
    #expect(failures.count == 1)
    #expect(rows(canvas.backdropFrame.image) == source)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070InvalidationDiscardsPendingAndReleasesCanvas() async throws {
    var canvas: CanvasView? = showingCanvas().0
    weak var released = canvas
    let session = try #require(canvas?.session)
    let gate = gated(try #require(canvas))
    defer { gate.releaseAll() }
    setRecipe(session, quarterTurns: 1)
    canvas?.refreshEditRecipe()
    try await whenever { gate.count == 1 }
    setRecipe(session, quarterTurns: 2)
    canvas?.refreshEditRecipe()
    canvas?.beginOpening()
    #expect(canvas?.backdropFrame.image == nil)
    canvas = nil
    #expect(released == nil, "held work does not retain a closed canvas")
    gate.release(0)
    await Task.yield()
    #expect(gate.count == 1, "invalidated pending work never enters the executor")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1070CloseCancelsHeldHandleAndCannotPublish() async throws {
    var canvas: CanvasView? = showingCanvas().0
    weak var released = canvas
    let session = try #require(canvas?.session)
    let cancelled = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let gate = gated(try #require(canvas), cancellation: cancelled)
    defer { gate.releaseAll() }
    var published = 0
    canvas?.onBackdropChange = { _ in published += 1 }
    setRecipe(session, quarterTurns: 1)
    canvas?.refreshEditRecipe()
    try await whenever { gate.count == 1 }
    canvas = nil
    #expect(released == nil, "the held executor does not own the Canvas")
    gate.release(0)
    try await whenever { cancelled.withLock { $0.count == 1 } }
    #expect(cancelled.withLock { $0 } == [true], "deinit cancelled the active handle")
    #expect(gate.count == 1, "close cannot schedule follow-up work")
    #expect(published == 0, "close cannot deliver pixels or callbacks")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048Fix1RenderNewImageWinsOverAPendingRender() async throws {
    let (canvas, session) = showingCanvas()
    var published: [[String]] = []
    canvas.onBackdropChange = { published.append(rows($0.image)) }
    let gate = gated(canvas)
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 1 }
    try await eventually("the render reached the executor") { gate.count == 1 }

    // Another image arrives with its own (identity) recipe while the turn for the image before is still drawing.
    session.editRecipeState = nil
    canvas.install(DecodedImage(image: fixture(["FE", "DC"]), sourcePixelSize: CGSize(width: 2, height: 2),
                                formatIdentifier: "public.png"))
    #expect(rows(canvas.backdropFrame.image) == ["FE", "DC"])
    gate.release(0)
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == ["FE",
                                                 "DC"], "a render for the image before never replaces this one")
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 2, height: 2))
    #expect(!published.contains(["DA", "EB", "FC"]))

    // An opening that starts while a render is pending is not filled by it either.
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    try await whenever { gate.count == 2 }
    try await eventually("the second render reached the executor") { gate.count == 2 }
    canvas.beginOpening()
    gate.release(1)
    await canvas.waitForRecipeRenders()
    #expect(canvas.backdropFrame.image == nil, "the opening shows nothing until its image is delivered")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048Fix1RenderFailureShowsDecodedAndReports() async {
    let (canvas, session) = showingCanvas()
    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == ["FED", "CBA"])

    var failures: [any Error] = []
    canvas.recipeRenderFailed = { failures.append($0) }
    canvas.renderRecipe = { _, _ in throw Unrenderable.noBitmap }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(rows(canvas.backdropFrame.image) == source, "the decoded image, not the last turn and not a blank canvas")
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2), "the size matches what is shown")
    #expect(failures.count == 1, "the failure is reported once")
    #expect(failures.first as? Unrenderable == .noBitmap)
}
