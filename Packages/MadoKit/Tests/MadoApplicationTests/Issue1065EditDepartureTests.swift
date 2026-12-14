import CoreGraphics
import Foundation
import MadoCore
import Testing
import MadoApplication

private func issue1065Image(_ number: Int) -> EditSessionImage {
    EditSessionImage(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!,
                     pixelRevision: UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", number))!,
                     location: URL(fileURLWithPath: "/photos/\(number).png"))
}

private let issue1065Turned = EditRecipe(orientation: Orientation(quarterTurns: 1))
private let issue1065Mark = AnnotationMark(rect: CGRect(x: 4, y: 5, width: 9, height: 8))

private func issue1065Marks() -> AnnotationDocument {
    var document = AnnotationDocument()
    document.add(issue1065Mark)
    return document
}

/// #1065 WI-1: each unsaved part is reported on its own, against the last saved checkpoint, and returning to the
/// checkpoint (4 × rotate, undo of the only mark, clearing the draft) reports nothing.
@Test func issue1065UnsavedPartsFollowTheCheckpoint() throws {
    var session = EditSession(image: issue1065Image(1))
    #expect(session.unsavedParts.isEmpty)
    try session.send(.recipe(issue1065Turned))
    #expect(session.unsavedParts == [.recipe])
    try session.send(.annotations(issue1065Marks()))
    #expect(session.unsavedParts == [.recipe, .annotations])
    try session.send(.cropDraft(CGRect(x: 1, y: 2, width: 3, height: 4)))
    #expect(session.unsavedParts == [.recipe, .annotations, .cropDraft])
    try session.send(.cropDraft(.zero))
    try session.send(.annotations(AnnotationDocument()))
    #expect(session.unsavedParts == [.recipe])
    for turns in 2...4 { try session.send(.recipe(EditRecipe(orientation: Orientation(quarterTurns: turns)))) }
    #expect(session.unsavedParts.isEmpty)
    #expect(!session.snapshot.isDirty)
    // A transient change (zoom, selection, tool) is never an unsaved part.
    try session.send(.transients(EditSessionTransients(zoom: 3, selection: "1", tool: "crop", focus: "canvas")))
    #expect(session.unsavedParts.isEmpty)
}

/// #1065 WI-1: a successful Save Copy moves the checkpoint, so the saved recipe is no longer unsaved; a failed one does
/// not; Export never does. An annotation-only crop counts as an annotation part.
@Test func issue1065UnsavedPartsAfterSaveAndExport() throws {
    var session = EditSession(image: issue1065Image(1))
    try session.send(.recipe(issue1065Turned))
    try session.send(.exported)
    #expect(session.unsavedParts == [.recipe])
    guard case .save(let failed) = try session.send(.beginSaveCopy) else { Issue.record("no save token"); return }
    try session.send(.saveFinished(failed, success: false))
    #expect(session.unsavedParts == [.recipe])
    guard case .save(let token) = try session.send(.beginSaveCopy) else { Issue.record("no save token"); return }
    try session.send(.saveFinished(token, success: true))
    #expect(session.unsavedParts.isEmpty)
    try session.send(.recipe(.identity))
    #expect(session.unsavedParts == [.recipe], "back to the original is now a change from the saved copy")
    var cropped = AnnotationDocument()
    cropped.setCrop(CGRect(x: 0, y: 0, width: 10, height: 10))
    try session.send(.annotations(cropped))
    #expect(session.unsavedParts == [.recipe, .annotations])
}

/// #1065 WI-1: 「保存副本」 runs the one save that writes every unsaved part; a mix no single save renders is refused.
@Test(arguments: [
    (EditSessionUnsavedParts(), EditDepartureSaveRoute.nothing),
    ([.recipe], .editedCopy),
    ([.annotations], .annotatedCopy),
    ([.recipe, .annotations], .unsupported),
    ([.cropDraft], .unsupported),
    ([.recipe, .cropDraft], .unsupported),
    ([.annotations, .cropDraft], .unsupported),
    ([.recipe, .annotations, .cropDraft], .unsupported),
] as [(EditSessionUnsavedParts, EditDepartureSaveRoute)])
func issue1065SaveRouteCoversEveryUnsavedPart(_ parts: EditSessionUnsavedParts, _ route: EditDepartureSaveRoute) {
    #expect(EditDepartureSaveRoute(unsaved: parts) == route)
}
