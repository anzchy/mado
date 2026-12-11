import CoreGraphics
import Foundation
import Testing
import MadoCore
@testable import MadoApplication

private let sessionCropSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let sessionLetters = Array("ABCDEFGHIJKL")
private let sessionSourceRows = ["ABCD", "EFGH", "IJKL"]

private func sessionCropImage(_ rows: [String] = sessionSourceRows) -> CGImage {
    let width = rows[0].count, height = rows.count
    let bytes = rows.flatMap { row in row.flatMap { letter -> [UInt8] in
        let index = sessionLetters.firstIndex(of: letter)!
        return [UInt8(12 + index * 19), UInt8(201 - index * 13), UInt8(23 + index * 17), 255]
    } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: sessionCropSpace,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func sessionCropRows(_ image: CGImage) -> [String] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: sessionCropSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let offset = (y * image.width + x) * 4
            let color = Array(bytes[offset..<offset + 4])
            return sessionLetters.first { letter in
                let index = sessionLetters.firstIndex(of: letter)!
                return color == [UInt8(12 + index * 19), UInt8(201 - index * 13), UInt8(23 + index * 17), 255]
            } ?? "?"
        })
    }
}

@MainActor private var cropKeepAlive: [AnyObject] = []

@MainActor private func cropShowingSession() async -> ViewerSession {
    let host = FakeSessionHost(), loadHost = LoadHost()
    let session = ViewerSession(host: host)
    session.imageLoader.host = loadHost
    let url = URL(fileURLWithPath: "/photos/A.jpg")
    session.openImage(url, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(url), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    cropKeepAlive += [host, loadHost]
    return session
}

@MainActor private func finishCropUndoEvent() {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropConfirmIsOneEventGroupedUndoStep() async {
    let session = await cropShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = true
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    #expect(session.confirmCrop(undoManager: undo, actionName: "Crop"))
    finishCropUndoEvent()
    #expect(undo.canUndo)
    #expect(undo.undoActionName == "Crop")
    undo.undo()
    #expect(session.editRecipe == .identity)
    #expect(!undo.canUndo)
    #expect(undo.canRedo)
    undo.redo()
    #expect(session.editRecipe.crop == CropRect(fromX: 1, fromY: 0, toX: 4, toY: 2,
                                                imageWidth: 4, imageHeight: 3))
    #expect(!undo.canRedo)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropSessionConfirmCancelUndoRedoAndZoom() async throws {
    let session = await cropShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    var changes = 0
    session.onEditRecipeChange = { changes += 1 }
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    #expect(session.pendingCrop == CropRect(fromX: 1, fromY: 0, toX: 4, toY: 2,
                                            imageWidth: 4, imageHeight: 3))
    #expect(session.editRecipe == .identity && !undo.canUndo && changes == 0)
    session.reportCanvasZoom(2.5)
    #expect(session.pendingCrop?.x == 1 && session.pendingCrop?.width == 3)
    #expect(session.setPendingCrop(fromX: 0, fromY: 0, toX: 2, toY: 2))
    session.cancelCrop()
    #expect(session.pendingCrop == nil && session.editRecipe == .identity)
    #expect(!undo.canUndo && changes == 0)

    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    #expect(session.confirmCrop(undoManager: undo, actionName: "Crop"))
    #expect(session.pendingCrop == nil && changes == 1 && undo.canUndo)
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BCD", "FGH"])
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 0, fromY: 0, toX: 2, toY: 2))
    session.cancelCrop()
    #expect(session.pendingCrop == nil && changes == 1 && undo.canUndo)
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BCD", "FGH"])
    undo.undo()
    #expect(session.editRecipe == .identity && !undo.canUndo && undo.canRedo)
    undo.redo()
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BCD", "FGH"])
    #expect(!undo.canRedo)
    #expect(changes == 3)

    session.rotate(.right, undoManager: undo)
    #expect(session.editRecipe.crop == CropRect(fromX: 1, fromY: 1, toX: 3, toY: 4,
                                                imageWidth: 3, imageHeight: 4))
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["FB", "GC", "HD"])
    session.flip(.horizontal, undoManager: undo)
    #expect(session.editRecipe.crop == CropRect(fromX: 0, fromY: 1, toX: 2, toY: 4,
                                                imageWidth: 3, imageHeight: 4))
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BF", "CG", "DH"])
    undo.undo()
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["FB", "GC", "HD"])
    undo.undo()
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BCD", "FGH"])
    undo.redo()
    undo.redo()
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe)) == ["BF", "CG", "DH"])
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropSessionGuardsAndImageLifecycle() async {
    let undo = UndoManager()
    undo.groupsByEvent = false
    let empty = ViewerSession(host: FakeSessionHost())
    #expect(!empty.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(!empty.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    #expect(!empty.confirmCrop(undoManager: undo))
    #expect(empty.pendingCrop == nil && !undo.canUndo)

    let session = await cropShowingSession()
    #expect(!session.beginCrop(sourceWidth: 0, sourceHeight: 3))
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: session.imageLoader.fileURL)
    #expect(!session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.pendingCrop == nil)
    session.annotateMode = nil
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    session.annotateMode = AnnotateModeState(itemID: nil, fileURL: session.imageLoader.fileURL)
    #expect(!session.confirmCrop(undoManager: undo))
    #expect(session.editRecipe == .identity && !undo.canUndo)
    session.annotateMode = nil
    let next = URL(fileURLWithPath: "/photos/B.jpg")
    session.openImage(next, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(next), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    #expect(session.pendingCrop == nil && session.editRecipe == .identity)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropSessionDraftTurnsWithContent() async throws {
    let session = await cropShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 3))
    #expect(session.setPendingCrop(fromX: 1, fromY: 0, toX: 4, toY: 2))
    session.rotate(.right, undoManager: undo)
    #expect(session.pendingCrop == CropRect(fromX: 1, fromY: 1, toX: 3, toY: 4,
                                            imageWidth: 3, imageHeight: 4))
    #expect(session.confirmCrop(undoManager: undo))
    #expect(sessionCropRows(try EditRecipeRenderer.render(sessionCropImage(), recipe: session.editRecipe))
            == ["FB", "GC", "HD"])
    undo.undo()
    #expect(session.editRecipe.crop == nil && session.editRecipe.orientation == .init(quarterTurns: 1))
    undo.undo()
    #expect(session.editRecipe == .identity)
}
