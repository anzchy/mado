import CoreGraphics
import Foundation
import Testing
import MadoCore
@testable import MadoApplication

// #1048 (P5-03 T1, EDIT-01): EditRecipe Orientation core, the one recipe transform, and rotate with undo/redo.

// MARK: - Fixture

/// Six distinct opaque colours. The fixture is 3 × 2, top row first:
///
///     A B C
///     D E F
///
/// so every corner (A, C, D, F) differs, and so do the middle pixels.
private enum Swatch: Character, CaseIterable {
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

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// An sRGB RGBA8 image from rows of swatch letters, top row first.
private func image(_ rows: [String]) -> CGImage {
    let width = rows[0].count, height = rows.count
    let bytes = rows.flatMap { row in row.flatMap { Swatch(rawValue: $0)!.rgba } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                   space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// The image read back as rows of swatch letters, top row first; "?" for a pixel that is no swatch.
private func rows(_ image: CGImage) -> [String] {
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
            return Swatch.allCases.first { $0.rgba == pixel }?.rawValue ?? "?"
        })
    }
}

private let source = ["ABC",
                      "DEF"]

/// Expected outputs, worked out by hand from the fixture (never with the transform under test).
private let expectedByOrientation: [(Orientation, [String])] = [
    (Orientation(quarterTurns: 0), ["ABC",
                                    "DEF"]),
    (Orientation(quarterTurns: 1), ["DA",
                                    "EB",
                                    "FC"]),
    (Orientation(quarterTurns: 2), ["FED",
                                    "CBA"]),
    (Orientation(quarterTurns: 3), ["CF",
                                    "BE",
                                    "AD"]),
    (Orientation(quarterTurns: 0, isMirrored: true), ["CBA",
                                                      "FED"]),
    (Orientation(quarterTurns: 1, isMirrored: true), ["FC",
                                                      "EB",
                                                      "DA"]),
    (Orientation(quarterTurns: 2, isMirrored: true), ["DEF",
                                                      "ABC"]),
    (Orientation(quarterTurns: 3, isMirrored: true), ["AD",
                                                      "BE",
                                                      "CF"]),
]

private func expected(_ orientation: Orientation) -> [String] {
    expectedByOrientation.first { $0.0 == orientation }!.1
}

// MARK: - WI-1: the pixel seam

@Test(.timeLimit(.minutes(2)), arguments: 0..<8)
func issue1048RenderOrientationPixelForPixel(_ index: Int) throws {
    let (orientation, want) = expectedByOrientation[index]
    let output = try EditRecipeRenderer.render(image(source), recipe: EditRecipe(orientation: orientation))
    #expect(output.width == want[0].count && output.height == want.count, "\(orientation)")
    #expect(rows(output) == want, "\(orientation)")
}

@Test(.timeLimit(.minutes(2))) func issue1048RenderOrientationValuesAreEightDistinct() {
    let all = Orientation.allCases
    #expect(all.count == 8)
    #expect(Set(all).count == 8)
    #expect(Set(all) == Set(expectedByOrientation.map(\.0)))
    #expect(EditRecipe.identity.orientation == .up)
    #expect(EditRecipe.identity.isIdentity)
    #expect(!EditRecipe(orientation: Orientation(quarterTurns: 1)).isIdentity)
    #expect(!EditRecipe(orientation: Orientation(quarterTurns: 0, isMirrored: true)).isIdentity)
}

@Test(.timeLimit(.minutes(2))) func issue1048RenderRotationsTurnTheShownImage() throws {
    // Turning right four times, or left after right, comes back; each turn shows the hand-worked pixels.
    var orientation = Orientation.up
    for want in [["DA", "EB", "FC"], ["FED", "CBA"], ["CF", "BE", "AD"], ["ABC", "DEF"]] {
        orientation = orientation.rotatedRight()
        #expect(rows(try EditRecipeRenderer.render(image(source), recipe: EditRecipe(orientation: orientation))) == want)
    }
    #expect(orientation == .up)
    for want in [["CF", "BE", "AD"], ["FED", "CBA"], ["DA", "EB", "FC"], ["ABC", "DEF"]] {
        orientation = orientation.rotatedLeft()
        #expect(rows(try EditRecipeRenderer.render(image(source), recipe: EditRecipe(orientation: orientation))) == want)
    }
    // A mirrored image turns as shown: the mirror ["CBA", "FED"] turned right reads ["FC", "EB", "DA"].
    let mirrored = Orientation(quarterTurns: 0, isMirrored: true)
    #expect(rows(try EditRecipeRenderer.render(image(source), recipe: EditRecipe(orientation: mirrored.rotatedRight())))
            == ["FC", "EB", "DA"])
    #expect(mirrored.rotatedRight().rotatedLeft() == mirrored)
}

@Test(.timeLimit(.minutes(2))) func issue1048RenderOrientedSizeSwapsOnQuarterTurns() {
    for (orientation, want) in expectedByOrientation {
        let size = orientation.orientedSize(width: 3, height: 2)
        #expect(size.width == want[0].count && size.height == want.count, "\(orientation)")
    }
}

// MARK: - WI-2: rotate with undo/redo

/// A Session showing one image (the loader settled), as the viewer has it before a rotate command.
@MainActor private func showingSession() async -> ViewerSession {
    let host = FakeSessionHost(), loadHost = LoadHost()
    let session = ViewerSession(host: host)
    session.imageLoader.host = loadHost
    let url = URL(fileURLWithPath: "/photos/A.jpg")
    session.openImage(url, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(url), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    keepAlive += [host, loadHost]
    return session
}
@MainActor private var keepAlive: [AnyObject] = []

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048UndoRestoresEachRotationStepByStep() async throws {
    let session = await showingSession()
    #expect(session.imageStatus == .showing)
    // Grouping is left to the Session: each rotate must be its own undo step without a run-loop event.
    let undo = UndoManager()
    undo.groupsByEvent = false
    var changes = 0
    session.onEditRecipeChange = { changes += 1 }
    #expect(session.editRecipe == .identity)

    session.rotate(.right, undoManager: undo)
    session.rotate(.right, undoManager: undo)
    session.rotate(.left, undoManager: undo)
    #expect(session.editRecipe.orientation == Orientation(quarterTurns: 1))
    #expect(changes == 3)
    // The Session's recipe drives the same transform: the shown image is the fixture turned right.
    #expect(rows(try EditRecipeRenderer.render(image(source), recipe: session.editRecipe)) == expected(.init(quarterTurns: 1)))

    // One Undo per rotation, newest first.
    for want in [Orientation(quarterTurns: 2), Orientation(quarterTurns: 1), .up] {
        #expect(undo.canUndo)
        undo.undo()
        #expect(session.editRecipe.orientation == want)
    }
    #expect(!undo.canUndo)
    #expect(changes == 6)
    #expect(rows(try EditRecipeRenderer.render(image(source), recipe: session.editRecipe)) == source)

    // Redo replays them in order.
    for want in [Orientation(quarterTurns: 1), Orientation(quarterTurns: 2), Orientation(quarterTurns: 1)] {
        #expect(undo.canRedo)
        undo.redo()
        #expect(session.editRecipe.orientation == want)
    }
    #expect(!undo.canRedo)
    #expect(changes == 9)

    // A new rotate after an Undo clears Redo, as on every Mac.
    undo.undo()
    session.rotate(.left, undoManager: undo)
    #expect(session.editRecipe.orientation == Orientation(quarterTurns: 1))
    #expect(!undo.canRedo)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048UndoRecipeBelongsToTheShownImage() async {
    let session = await showingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    session.rotate(.right, undoManager: undo)
    #expect(session.editRecipe.orientation == Orientation(quarterTurns: 1))

    // Opening another image starts from the identity recipe.
    let next = URL(fileURLWithPath: "/photos/B.jpg")
    session.openImage(next, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(next), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    #expect(session.editRecipe == .identity)

    // Dropping the recipe also drops its undo steps, so Undo cannot turn the next image.
    var changes = 0
    session.onEditRecipeChange = { changes += 1 }
    session.dropEditRecipe(undoManager: undo)
    #expect(!undo.canUndo && !undo.canRedo)
    #expect(session.editRecipe == .identity)

    session.rotate(.left, undoManager: undo)
    #expect(session.editRecipe.orientation == Orientation(quarterTurns: 3))
    session.dropEditRecipe(undoManager: undo)
    #expect(session.editRecipe == .identity)
    #expect(changes == 2, "the rotate and the drop of a non-identity recipe each tell the host")
    #expect(!undo.canUndo)
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048UndoNoRotateWithoutAShownImageOrInAnnotateMode() async {
    let undo = UndoManager()
    undo.groupsByEvent = false

    let empty = ViewerSession(host: FakeSessionHost())
    empty.rotate(.right, undoManager: undo)
    #expect(empty.editRecipe == .identity)
    #expect(!undo.canUndo)

    let session = await showingSession()
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: session.imageLoader.fileURL)
    session.rotate(.right, undoManager: undo)
    #expect(session.editRecipe == .identity, "Annotate Mode is separate and untouched (EDIT-07)")
    #expect(!undo.canUndo)
}

// MARK: - WI-3: static images only

@Test(.timeLimit(.minutes(2))) func issue1048EditableStaticFormatsOnly() {
    for editable in ["public.jpeg", "public.png", "public.heic", "public.tiff", "org.webmproject.webp", "com.microsoft.bmp"] {
        #expect(EditRecipe.isEditable(formatIdentifier: editable), "\(editable)")
    }
    for refused in ["com.compuserve.gif", "com.adobe.pdf", "com.adobe.raw-image", "com.canon.cr2-raw-image",
                    "com.sony.arw-raw-image", "com.nikon.raw-image", "public.camera-raw-image", "public.plain-text"] {
        #expect(!EditRecipe.isEditable(formatIdentifier: refused), "\(refused)")
    }
    #expect(!EditRecipe.isEditable(formatIdentifier: nil), "an unknown format is not edited")
}

@Test(.timeLimit(.minutes(2))) @MainActor func issue1048EditableOnlyWhileViewingAShownStaticImage() async {
    let empty = ViewerSession(host: FakeSessionHost())
    #expect(!empty.canEditRecipe(formatIdentifier: "public.jpeg"))

    let session = await showingSession()
    #expect(session.canEditRecipe(formatIdentifier: "public.jpeg"))
    #expect(!session.canEditRecipe(formatIdentifier: "com.compuserve.gif"))
    #expect(!session.canEditRecipe(formatIdentifier: nil))
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: session.imageLoader.fileURL)
    #expect(!session.canEditRecipe(formatIdentifier: "public.jpeg"))
}
