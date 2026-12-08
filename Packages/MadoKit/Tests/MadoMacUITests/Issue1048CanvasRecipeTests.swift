import AppKit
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

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasShowsTheImageThroughTheRecipe() {
    let (canvas, session) = showingCanvas()
    #expect(canvas.formatIdentifier == "public.png")
    #expect(rows(canvas.backdropFrame.image) == source)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))

    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == ["DA",
                                                 "EB",
                                                 "FC"])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 2, height: 3), "a quarter turn swaps the shown size")

    setRecipe(session, quarterTurns: 2)
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == ["FED",
                                                 "CBA"])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasAnnotateModeSeesTheImageAsDecoded() {
    let (canvas, session) = showingCanvas()
    setRecipe(session, quarterTurns: 1)
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: nil)
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == source)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2))
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasUnrenderableRecipeShowsTheDecodedImage() {
    let (canvas, session) = showingCanvas()
    canvas.renderRecipe = { _, _ in throw Unrenderable.noBitmap }
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    #expect(rows(canvas.backdropFrame.image) == source, "the decoded image, never a blank canvas")
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 3, height: 2), "the size matches what is shown")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048CanvasForgetsTheImageWhenAnotherOpensOrFails() {
    let (canvas, session) = showingCanvas()
    canvas.beginOpening()
    #expect(canvas.formatIdentifier == nil)
    setRecipe(session, quarterTurns: 1)
    canvas.refreshEditRecipe()
    #expect(canvas.backdropFrame.image == nil, "nothing delivered, nothing to show again")

    canvas.install(DecodedImage(image: fixture(source), sourcePixelSize: CGSize(width: 3, height: 2),
                                formatIdentifier: "com.compuserve.gif"))
    #expect(canvas.formatIdentifier == "com.compuserve.gif")
    canvas.showFailure()
    #expect(canvas.formatIdentifier == nil)
    canvas.refreshEditRecipe()
    #expect(canvas.backdropFrame.image == nil)
}
