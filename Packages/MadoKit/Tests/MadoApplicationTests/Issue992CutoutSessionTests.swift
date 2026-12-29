import Foundation
import Testing
import MadoCore
@testable import MadoApplication

@MainActor private var cutoutKeepAlive: [AnyObject] = []

@MainActor private func cutoutShowingSession() async -> ViewerSession {
    let host = FakeSessionHost(), loadHost = LoadHost()
    let session = ViewerSession(host: host)
    session.imageLoader.host = loadHost
    let url = URL(fileURLWithPath: "/photos/A.jpg")
    session.openImage(url, maximumPixelSize: 512) {
        try await AccessImageSource.open(.fileGrant(url), access: LoadLeases(), pipeline: LoadPipeline())
    }
    await session.imageLoader.loadTask?.value
    cutoutKeepAlive += [host, loadHost]
    return session
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutSessionUndoRedoSelectiveRemoveAndRotationRefusal() async throws {
    let session = await cutoutShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    let first = try session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10,
                                      undoManager: undo, actionName: "A")
    #expect(session.editRecipe.cutouts == [first] && undo.canUndo)
    #expect(undo.undoActionName == "A")
    let second = try session.addCutout(top: 6, bottom: 7, sourceWidth: 4, sourceHeight: 10,
                                       undoManager: undo, actionName: "B")
    #expect(session.editRecipe.cutouts == [first, second])
    let before = session.editRecipe
    #expect(session.rotate(.right, undoManager: undo) == .axesWouldSwap)
    #expect(session.editRecipe == before && undo.undoActionName == "B")
    try session.removeCutout(id: first.id, undoManager: undo, actionName: "C")
    #expect(session.editRecipe.cutouts == [second] && undo.undoActionName == "C")
    undo.undo()
    #expect(session.editRecipe.cutouts == [first, second])
    undo.undo()
    #expect(session.editRecipe.cutouts == [first])
    undo.undo()
    #expect(session.editRecipe.isIdentity)
    undo.redo(); undo.redo(); undo.redo()
    #expect(session.editRecipe.cutouts == [second])
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutSessionPendingCropUsesJoinedHeight() async throws {
    let session = await cutoutShowingSession()
    _ = try session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10,
                               undoManager: nil, actionName: nil)
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 10))
    #expect(session.setPendingCrop(fromX: 0, fromY: 6, toX: 4, toY: 10))
    #expect(session.pendingCrop?.y == 6 && session.pendingCrop?.height == 2)
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutCountsAsUnsavedRecipeAndUndoClearsIt() throws {
    let image = EditSessionImage(id: UUID(), pixelRevision: UUID(),
                                 location: URL(fileURLWithPath: "/photos/A.jpg"))
    var session = EditSession(image: image)
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 3)
    try session.send(.recipe(recipe))
    #expect(session.snapshot.isDirty && session.unsavedParts.contains(.recipe))
    try session.send(.recipe(.identity))
    #expect(!session.snapshot.isDirty && session.unsavedParts.isEmpty)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutPendingDraftTracksFlipAndNewBand() async throws {
    let session = await cutoutShowingSession()
    _ = try session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10,
                               undoManager: nil, actionName: nil)
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 10))
    #expect(session.setPendingCrop(fromX: 0, fromY: 1, toX: 4, toY: 3))
    #expect(session.flip(.vertical, undoManager: nil) == nil)
    #expect(session.pendingCrop?.y == 5 && session.pendingCrop?.height == 2)
    _ = try session.addCutout(top: 0, bottom: 1, sourceWidth: 4, sourceHeight: 10,
                               undoManager: nil, actionName: nil)
    #expect(session.pendingCrop?.y == 4 && session.pendingCrop?.height == 2)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutPendingDraftUndoRedoRestoresEdgesAndKeepsLaterUserChange() async throws {
    let session = await cutoutShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 10))
    #expect(session.setPendingCrop(fromX: 0, fromY: 2, toX: 4, toY: 8))
    let original = session.pendingCrop
    let band = try session.addCutout(top: 2, bottom: 3, sourceWidth: 4, sourceHeight: 10,
                                      undoManager: undo, actionName: "Cut-out")
    #expect(session.pendingCrop?.y == 2 && session.pendingCrop?.height == 5)
    undo.undo()
    #expect(session.pendingCrop == original)
    undo.redo()
    #expect(session.pendingCrop?.y == 2 && session.pendingCrop?.height == 5)
    #expect(session.setPendingCrop(fromX: 0, fromY: 4, toX: 4, toY: 7))
    undo.undo()
    #expect(session.pendingCrop?.y == 5 && session.pendingCrop?.height == 3)
    undo.redo()
    try session.removeCutout(id: band.id, undoManager: nil, actionName: nil)
    #expect(session.pendingCrop?.y == 5 && session.pendingCrop?.height == 3)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutRedoKeepsUserDraftWhenBandWouldEmptyIt() async throws {
    let session = await cutoutShowingSession()
    let undo = UndoManager()
    undo.groupsByEvent = false
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 10))
    #expect(session.setPendingCrop(fromX: 0, fromY: 2, toX: 4, toY: 8))
    _ = try session.addCutout(top: 2, bottom: 3, sourceWidth: 4, sourceHeight: 10,
                               undoManager: undo, actionName: "Cut-out")
    undo.undo()
    #expect(session.setPendingCrop(fromX: 0, fromY: 2, toX: 4, toY: 3))
    let userDraft = session.pendingCrop
    undo.redo()
    #expect(session.pendingCrop == userDraft)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutSessionRefusesUnavailableActionsAndRestoresDraftOnRemove() async throws {
    let empty = ViewerSession()
    #expect(throws: CutoutFailure.unavailable) {
        try empty.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 10,
                             undoManager: nil, actionName: nil)
    }
    #expect(throws: CutoutFailure.unavailable) {
        try empty.removeCutout(id: UUID(), undoManager: nil, actionName: nil)
    }
    let session = await cutoutShowingSession()
    let band = try session.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10,
                                     undoManager: nil, actionName: nil)
    #expect(session.beginCrop(sourceWidth: 4, sourceHeight: 10))
    #expect(session.setPendingCrop(fromX: 0, fromY: 1, toX: 4, toY: 4))
    try session.removeCutout(id: band.id, undoManager: nil, actionName: nil)
    #expect(session.pendingCrop?.y == 1 && session.pendingCrop?.height == 5)
}
