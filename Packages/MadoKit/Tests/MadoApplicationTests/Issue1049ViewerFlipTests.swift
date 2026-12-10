import CoreGraphics
import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #1049 (P5-03 T2, EDIT-01): literal displayed pixels and the ViewerSession flip undo route.
// The expected rasters are independent of Orientation's implementation.

private enum FlipSwatch: Character, CaseIterable {
    case a = "A", b = "B", c = "C", d = "D", e = "E", f = "F"

    var rgba: [UInt8] {
        switch self {
        case .a: [255, 0, 0, 255]
        case .b: [0, 255, 0, 255]
        case .c: [0, 0, 255, 255]
        case .d: [255, 255, 0, 255]
        case .e: [0, 255, 255, 255]
        case .f: [255, 0, 255, 255]
        }
    }
}

private let flipColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let flipSource = ["ABC", "DEF"]

private func flipImage(_ rows: [String]) -> CGImage {
    let width = rows[0].count, height = rows.count
    let bytes = rows.flatMap { row in row.flatMap { FlipSwatch(rawValue: $0)!.rgba } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: flipColorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func flipRows(_ image: CGImage) -> [String] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: flipColorSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let i = (y * image.width + x) * 4
            let pixel = Array(bytes[i..<i + 4])
            return FlipSwatch.allCases.first { $0.rgba == pixel }?.rawValue ?? "?"
        })
    }
}

private func flipRendered(_ orientation: Orientation) throws -> [String] {
    flipRows(try EditRecipeRenderer.render(flipImage(flipSource), recipe: EditRecipe(orientation: orientation)))
}

private let flipOracle: [(orientation: Orientation, shown: [String], horizontal: [String], vertical: [String])] = [
    (.init(quarterTurns: 0), ["ABC", "DEF"], ["CBA", "FED"], ["DEF", "ABC"]),
    (.init(quarterTurns: 1), ["DA", "EB", "FC"], ["AD", "BE", "CF"], ["FC", "EB", "DA"]),
    (.init(quarterTurns: 2), ["FED", "CBA"], ["DEF", "ABC"], ["CBA", "FED"]),
    (.init(quarterTurns: 3), ["CF", "BE", "AD"], ["FC", "EB", "DA"], ["AD", "BE", "CF"]),
    (.init(quarterTurns: 0, isMirrored: true), ["CBA", "FED"], ["ABC", "DEF"], ["FED", "CBA"]),
    (.init(quarterTurns: 1, isMirrored: true), ["FC", "EB", "DA"], ["CF", "BE", "AD"], ["DA", "EB", "FC"]),
    (.init(quarterTurns: 2, isMirrored: true), ["DEF", "ABC"], ["FED", "CBA"], ["ABC", "DEF"]),
    (.init(quarterTurns: 3, isMirrored: true), ["AD", "BE", "CF"], ["DA", "EB", "FC"], ["CF", "BE", "AD"]),
]

// MARK: - WI-1: screen-axis pixels and algebra

@Test(.timeLimit(.minutes(2)), arguments: 0..<8)
func issue1049OrientationFlipMatchesLiteralPixels(_ index: Int) throws {
    let example = flipOracle[index]
    #expect(try flipRendered(example.orientation) == example.shown)
    let horizontal = example.orientation.flippedHorizontally()
    let vertical = example.orientation.flippedVertically()
    #expect(try flipRendered(horizontal) == example.horizontal)
    #expect(try flipRendered(vertical) == example.vertical)
    let horizontalSize = horizontal.orientedSize(width: 3, height: 2)
    let verticalSize = vertical.orientedSize(width: 3, height: 2)
    #expect(horizontalSize.width == example.horizontal[0].count && horizontalSize.height == example.horizontal.count)
    #expect(verticalSize.width == example.vertical[0].count && verticalSize.height == example.vertical.count)
}

@Test(.timeLimit(.minutes(2)))
func issue1049OrientationFlipLawsHoldForAllEightStates() throws {
    for example in flipOracle {
        let start = example.orientation
        #expect(start.flippedHorizontally().flippedHorizontally() == start)
        #expect(start.flippedVertically().flippedVertically() == start)
        #expect(start.flippedHorizontally().flippedVertically() == start.rotatedRight().rotatedRight())
        #expect(try flipRendered(start.flippedHorizontally().flippedVertically())
                == flipRendered(start.rotatedRight().rotatedRight()))
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1049OrientationFlipAndRotationOrderUsesDisplayedAxes() throws {
    #expect(try flipRendered(Orientation.up.rotatedRight().flippedHorizontally()) == ["AD", "BE", "CF"])
    #expect(try flipRendered(Orientation.up.flippedHorizontally().rotatedRight()) == ["FC", "EB", "DA"])
    #expect(try flipRendered(Orientation.up.rotatedRight().flippedVertically()) == ["FC", "EB", "DA"])
    #expect(try flipRendered(Orientation.up.flippedVertically().rotatedRight()) == ["AD", "BE", "CF"])
}

// MARK: - WI-2: session command and real UndoManager

@MainActor private var flipKeepAlive: [AnyObject] = []

@MainActor private func flipShowingSession() async -> ViewerSession {
    let host = FakeSessionHost(), loadHost = LoadHost()
    let session = ViewerSession(host: host)
    session.imageLoader.host = loadHost
    let url = URL(fileURLWithPath: "/photos/A.jpg")
    session.openImage(url, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(url), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    flipKeepAlive += [host, loadHost]
    return session
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1049SessionMixedCommandsUndoRedoEachPreviewStep() async throws {
    let session = await flipShowingSession()
    #expect(session.imageStatus == .showing)
    let undo = UndoManager()
    undo.groupsByEvent = true
    let image = flipImage(flipSource)
    func preview() throws -> [String] {
        flipRows(try EditRecipeRenderer.render(image, recipe: session.editRecipe))
    }

    session.rotate(.right, undoManager: undo, actionName: "Rotate Right")
    #expect(try preview() == ["DA", "EB", "FC"])
    session.flip(.horizontal, undoManager: undo, actionName: "Flip Horizontal")
    #expect(try preview() == ["AD", "BE", "CF"])
    session.flip(.vertical, undoManager: undo, actionName: "Flip Vertical")
    #expect(try preview() == ["CF", "BE", "AD"])
    #expect(undo.undoActionName.contains("Flip Vertical"))

    for want in [["AD", "BE", "CF"], ["DA", "EB", "FC"], ["ABC", "DEF"]] {
        #expect(undo.canUndo)
        undo.undo()
        #expect(try preview() == want)
    }
    #expect(!undo.canUndo)
    for want in [["DA", "EB", "FC"], ["AD", "BE", "CF"], ["CF", "BE", "AD"]] {
        #expect(undo.canRedo)
        undo.redo()
        #expect(try preview() == want)
    }
    #expect(!undo.canRedo)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1049SessionTwiceIsIdentityButTwoUndoStepsAndNewBranchClearsRedo() async throws {
    let session = await flipShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = true
    session.flip(.horizontal, undoManager: undo)
    session.flip(.horizontal, undoManager: undo)
    #expect(session.editRecipe == .identity)
    undo.undo()
    #expect(try flipRendered(session.editRecipe.orientation) == ["CBA", "FED"])
    undo.undo()
    #expect(try flipRendered(session.editRecipe.orientation) == flipSource)
    #expect(!undo.canUndo)
    undo.redo()
    session.flip(.vertical, undoManager: undo)
    #expect(try flipRendered(session.editRecipe.orientation) == ["FED", "CBA"])
    #expect(!undo.canRedo)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1049SessionFlipBelongsToShownImage() async throws {
    let session = await flipShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = true
    session.flip(.horizontal, undoManager: undo)
    #expect(try flipRendered(session.editRecipe.orientation) == ["CBA", "FED"])

    let next = URL(fileURLWithPath: "/photos/B.jpg")
    session.openImage(next, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(next), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    #expect(session.editRecipe == .identity)
    session.dropEditRecipe(undoManager: undo)
    #expect(!undo.canUndo && !undo.canRedo)
    session.flip(.vertical, undoManager: undo)
    #expect(try flipRendered(session.editRecipe.orientation) == ["DEF", "ABC"])
    undo.undo()
    #expect(session.editRecipe == .identity)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1049SessionFlipGuardsNoImageAnnotateAndUnsupportedFormats() async {
    let undo = UndoManager()
    undo.groupsByEvent = true
    let empty = ViewerSession(host: FakeSessionHost())
    empty.flip(.horizontal, undoManager: undo)
    #expect(empty.editRecipe == .identity && !undo.canUndo)
    #expect(!empty.canEditRecipe(formatIdentifier: "public.jpeg"))

    let session = await flipShowingSession()
    #expect(session.canEditRecipe(formatIdentifier: "public.jpeg"))
    for format in ["com.compuserve.gif", "com.adobe.pdf", "com.adobe.raw-image"] {
        #expect(!session.canEditRecipe(formatIdentifier: format))
    }
    #expect(!session.canEditRecipe(formatIdentifier: nil))
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: session.imageLoader.fileURL)
    session.flip(.vertical, undoManager: undo)
    #expect(session.editRecipe == .identity && !undo.canUndo)
}
