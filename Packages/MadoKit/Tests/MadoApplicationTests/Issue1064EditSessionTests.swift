import CoreGraphics
import Foundation
import MadoCore
import Testing
@testable import MadoApplication

private func image(_ number: Int, animated: Bool = false) -> EditSessionImage {
    EditSessionImage(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))!,
                     pixelRevision: UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", number))!,
                     location: URL(fileURLWithPath: "/photos/\(number).png"), isAnimated: animated)
}

private final class EditSessionBox {
    var value: EditSession
    init(image: EditSessionImage) { value = EditSession(image: image) }
    var snapshot: EditSessionSnapshot { value.snapshot }
}

private func send(_ event: EditSessionEvent, to session: EditSessionBox) throws -> EditSessionDecision {
    let result = try? session.value.send(event)
    return try #require(result)
}

private let turned = EditRecipe(orientation: Orientation(quarterTurns: 1))
private let mark = AnnotationMark(rect: CGRect(x: 4, y: 5, width: 9, height: 8))

@Test func issue1064IdentityAndUndo() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(.identity), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    for turns in 1...4 {
        let recipe = EditRecipe(orientation: Orientation(quarterTurns: turns))
        #expect(try send(.recipe(recipe), to: session) == .none)
        #expect(session.snapshot.isDirty == (turns != 4))
    }
    let mirrored = EditRecipe(orientation: Orientation(quarterTurns: 0, isMirrored: true))
    #expect(try send(.recipe(mirrored), to: session) == .none)
    #expect(session.snapshot.isDirty)
    #expect(try send(.recipe(.identity), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    for orientation in Orientation.allCases {
        #expect(try send(.recipe(EditRecipe(orientation: orientation)), to: session) == .none)
        #expect(session.snapshot.isDirty == (orientation != .up))
    }
    #expect(try send(.recipe(.identity), to: session) == .none)
    #expect(!session.snapshot.isDirty)
}

@Test func issue1064UnifiedDirty() throws {
    let session = EditSessionBox(image: image(1))
    let transients = EditSessionTransients(zoom: 2.5, selection: "mark-2", tool: "crop", focus: "canvas")
    #expect(try send(.transients(transients), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    #expect(session.snapshot.transients == transients)
    #expect(try send(.cropDraft(.zero), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    let crop = CGRect(x: 3, y: 4, width: 20, height: 30)
    #expect(try send(.cropDraft(crop), to: session) == .none)
    #expect(session.snapshot.isDirty)
    #expect(session.snapshot.cropDraft == crop)
    #expect(try send(.cropDraft(nil), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    var annotations = AnnotationDocument()
    annotations.add(mark)
    #expect(try send(.annotations(annotations), to: session) == .none)
    #expect(session.snapshot.isDirty)
    #expect(session.snapshot.annotations.marks == [mark])
    let didUndo = annotations.undo()
    #expect(didUndo)
    #expect(try send(.annotations(annotations), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(session.snapshot.image == image(1))
    #expect(session.snapshot.recipe == turned)
    #expect(session.snapshot.transients == transients)
}

@Test func issue1064DepartureGuard() throws {
    let clean = EditSessionBox(image: image(1))
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: clean) == .proceed)
    #expect(try send(.requestDeparture(.close), to: clean) == .ignored)
    #expect(try send(.departureFailed, to: clean) == .abort)
    #expect(clean.snapshot.image == image(1))

    let dirty = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: dirty) == .none)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    #expect(try send(.requestDeparture(.quit), to: dirty) == .ignored)
    #expect(try send(.cancelDeparture, to: dirty) == .abort)
    #expect(dirty.snapshot.recipe == turned && dirty.snapshot.isDirty)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    #expect(try send(.discardAndProceed, to: dirty) == .proceed)
    #expect(dirty.snapshot.image == image(1) && dirty.snapshot.isDirty)
    #expect(try send(.departureFailed, to: dirty) == .abort)
    #expect(dirty.snapshot.image == image(1) && dirty.snapshot.isDirty)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    #expect(try send(.discardAndProceed, to: dirty) == .proceed)
    #expect(try send(.departureCompleted(replacement: image(2)), to: dirty) == .none)
    #expect(dirty.snapshot.image == image(2) && !dirty.snapshot.isDirty)
}

@Test func issue1064CompletedCloseAndQuitReleasePendingTransition() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.requestDeparture(.close), to: session) == .proceed)
    #expect(try send(.departureCompleted(replacement: nil), to: session) == .none)
    #expect(try send(.requestDeparture(.quit), to: session) == .proceed)
    #expect(try send(.departureCompleted(replacement: nil), to: session) == .none)
    #expect(try send(.requestDeparture(.close), to: session) == .proceed)
}

@Test func issue1064EditAfterReadyDepartureCannotBeLost() throws {
    for destination in [EditSessionDeparture.replace(image(2).id), .close, .quit] {
        let session = EditSessionBox(image: image(1))
        #expect(try send(.requestDeparture(destination), to: session) == .proceed)
        #expect(try send(.recipe(turned), to: session) == .none)
        #expect(session.snapshot.isDirty)
        let replacement: EditSessionImage? = destination == .replace(image(2).id) ? image(2) : nil
        #expect(try send(.departureCompleted(replacement: replacement), to: session) == .ask)
        #expect(session.snapshot.image == image(1))
        #expect(session.snapshot.recipe == turned && session.snapshot.isDirty)
    }
}

@Test func issue1064SaveCheckpoint() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: session) == .none)
    let first = try #require(try send(.beginSaveCopy, to: session).saveToken)
    #expect(first.imageID == image(1).id && first.pixelRevision == image(1).pixelRevision)
    #expect(try send(.recipe(EditRecipe(orientation: Orientation(quarterTurns: 2))), to: session) == .none)
    #expect(try send(.saveFinished(first, success: true), to: session) == .none)
    #expect(session.snapshot.isDirty)
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    #expect(try send(.recipe(.identity), to: session) == .none)
    #expect(session.snapshot.isDirty)
    let second = try #require(try send(.beginSaveCopy, to: session).saveToken)
    #expect(try send(.saveFinished(second, success: false), to: session) == .none)
    #expect(session.snapshot.isDirty)
}

@Test func issue1064DepartureSaveFreeze() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(try send(.requestDeparture(.close), to: session) == .ask)
    let token = try #require(try send(.saveAndProceed, to: session).saveToken)
    #expect(session.snapshot.isFrozen)
    #expect(try send(.recipe(.identity), to: session) == .ignored)
    #expect(try send(.requestDeparture(.quit), to: session) == .ignored)
    #expect(try send(.saveFinished(token, success: false), to: session) == .abort)
    #expect(!session.snapshot.isFrozen && session.snapshot.isDirty)
    #expect(try send(.requestDeparture(.close), to: session) == .ask)
    let retry = try #require(try send(.saveAndProceed, to: session).saveToken)
    #expect(try send(.saveFinished(retry, success: true), to: session) == .proceed)
    #expect(!session.snapshot.isDirty)
}

@Test func issue1064SourceChanges() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(try send(.sourceChanged(.pixelsChanged), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .pixelsChanged)
    #expect(session.snapshot.image.pixelRevision == image(1).pixelRevision)
    let moved = URL(fileURLWithPath: "/other/renamed.png")
    #expect(try send(.sourceChanged(.moved(moved)), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .moved && session.snapshot.image.location == moved)
    #expect(try send(.sourceChanged(.deleted), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .deleted && session.snapshot.isDirty)
    #expect(try send(.sourceChanged(.unmounted), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .unmounted && session.snapshot.recipe == turned)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: session) == .ask)
    #expect(try send(.discardAndProceed, to: session) == .proceed)
    #expect(try send(.departureCompleted(replacement: image(3)), to: session) == .ignored)
    #expect(session.snapshot.image.id == image(1).id)
}

@Test func issue1064AnimatedRefusal() throws {
    let session = EditSessionBox(image: image(1, animated: true))
    #expect(try send(.recipe(turned), to: session) == .ignored)
    #expect(!session.snapshot.isEditable)
    var annotations = AnnotationDocument()
    annotations.add(mark)
    #expect(try send(.annotations(annotations), to: session) == .ignored)
    #expect(try send(.cropDraft(CGRect(x: 0, y: 0, width: 2, height: 2)), to: session) == .ignored)
    #expect(!session.snapshot.isDirty)
}

@Test func issue1064SaveAndExport() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(try send(.exported, to: session) == .none)
    #expect(session.snapshot.isDirty)
    let token = try #require(try send(.beginSaveCopy, to: session).saveToken)
    #expect(try send(.saveFinished(token, success: true), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    #expect(try send(.recipe(.identity), to: session) == .none)
    #expect(session.snapshot.isDirty)
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(!session.snapshot.isDirty)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: session) == .proceed)
    #expect(try send(.departureCompleted(replacement: image(2)), to: session) == .none)
    #expect(try send(.saveFinished(token, success: true), to: session) == .ignored)
    #expect(session.snapshot.image == image(2) && !session.snapshot.isDirty)
}

private extension EditSessionDecision {
    var saveToken: EditSessionSaveToken? {
        if case let .save(token) = self { return token }
        return nil
    }
}
