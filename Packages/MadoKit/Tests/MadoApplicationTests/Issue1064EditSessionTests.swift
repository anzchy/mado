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
    let cleanAttempt = try #require(try send(.requestDeparture(.replace(image(2).id)), to: clean).departureAttempt)
    #expect(try send(.requestDeparture(.close), to: clean) == .ignored)
    #expect(try send(.departureFailed(attempt: cleanAttempt), to: clean) == .abort)
    #expect(clean.snapshot.image == image(1))

    let dirty = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: dirty) == .none)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    #expect(try send(.requestDeparture(.quit), to: dirty) == .ignored)
    #expect(try send(.cancelDeparture, to: dirty) == .abort)
    #expect(dirty.snapshot.recipe == turned && dirty.snapshot.isDirty)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    let first = try #require(try send(.discardAndProceed, to: dirty).departureAttempt)
    #expect(dirty.snapshot.image == image(1) && dirty.snapshot.isDirty)
    #expect(try send(.departureFailed(attempt: first), to: dirty) == .abort)
    #expect(dirty.snapshot.image == image(1) && dirty.snapshot.isDirty)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: dirty) == .ask)
    let second = try #require(try send(.discardAndProceed, to: dirty).departureAttempt)
    #expect(try send(.departureCompleted(attempt: second, replacement: image(2)), to: dirty) == .none)
    #expect(dirty.snapshot.image == image(2) && !dirty.snapshot.isDirty)
}

@Test func issue1064CompletedCloseAndQuitReleasePendingTransition() throws {
    let session = EditSessionBox(image: image(1))
    let close = try #require(try send(.requestDeparture(.close), to: session).departureAttempt)
    #expect(try send(.departureCompleted(attempt: close, replacement: nil), to: session) == .none)
    let quit = try #require(try send(.requestDeparture(.quit), to: session).departureAttempt)
    #expect(try send(.departureCompleted(attempt: quit, replacement: nil), to: session) == .none)
    #expect(try send(.requestDeparture(.close), to: session).departureAttempt != nil)
}

@Test func issue1064EditAfterReadyDepartureCannotBeLost() throws {
    for destination in [EditSessionDeparture.replace(image(2).id), .close, .quit] {
        let session = EditSessionBox(image: image(1))
        let attempt = try #require(try send(.requestDeparture(destination), to: session).departureAttempt)
        #expect(try send(.recipe(turned), to: session) == .none)
        #expect(session.snapshot.isDirty)
        let replacement: EditSessionImage? = destination == .replace(image(2).id) ? image(2) : nil
        #expect(try send(.departureCompleted(attempt: attempt, replacement: replacement), to: session) == .ask)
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
    #expect(try send(.saveFinished(retry, success: true), to: session).departureAttempt != nil)
    #expect(!session.snapshot.isDirty)
}

@Test func issue1064SourceChanges() throws {
    let session = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: session) == .none)
    #expect(try send(.sourceChanged(imageID: image(1).id, pixelRevision: image(1).pixelRevision, change: .pixelsChanged), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .pixelsChanged)
    #expect(session.snapshot.image.pixelRevision == image(1).pixelRevision)
    let moved = URL(fileURLWithPath: "/other/renamed.png")
    #expect(try send(.sourceChanged(imageID: image(1).id, pixelRevision: image(1).pixelRevision, change: .moved(moved)), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .moved && session.snapshot.image.location == moved)
    #expect(try send(.sourceChanged(imageID: image(1).id, pixelRevision: image(1).pixelRevision, change: .deleted), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .deleted && session.snapshot.isDirty)
    #expect(try send(.sourceChanged(imageID: image(1).id, pixelRevision: image(1).pixelRevision, change: .unmounted), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .unmounted && session.snapshot.recipe == turned)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: session) == .ask)
    let attempt = try #require(try send(.discardAndProceed, to: session).departureAttempt)
    #expect(try send(.departureCompleted(attempt: attempt, replacement: image(3)), to: session) == .ignored)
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
    let attempt = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(try send(.departureCompleted(attempt: attempt, replacement: image(2)), to: session) == .none)
    #expect(try send(.saveFinished(token, success: true), to: session) == .ignored)
    #expect(session.snapshot.image == image(2) && !session.snapshot.isDirty)
}

@Test func issue1064SameTargetRetryRejectsOldDepartureCallbacks() throws {
    let session = EditSessionBox(image: image(1))
    let first = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(try send(.departureFailed(attempt: first), to: session) == .abort)
    let second = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(first != second)
    #expect(try send(.departureCompleted(attempt: first, replacement: image(2)), to: session) == .ignored)
    #expect(session.snapshot.image == image(1))
    #expect(try send(.departureFailed(attempt: first), to: session) == .ignored)
    #expect(try send(.departureCompleted(attempt: second, replacement: image(2)), to: session) == .none)
    #expect(session.snapshot.image == image(2))
}

@Test func issue1064OldSourceEventsCannotChangeCurrentGeneration() throws {
    let session = EditSessionBox(image: image(1))
    let attempt = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(try send(.departureCompleted(attempt: attempt, replacement: image(2)), to: session) == .none)
    #expect(try send(.recipe(turned), to: session) == .none)
    let before = session.snapshot
    for change in [EditSessionSourceChange.pixelsChanged, .moved(URL(fileURLWithPath: "/old/path.png")), .deleted, .unmounted] {
        #expect(try send(.sourceChanged(imageID: image(1).id, pixelRevision: image(1).pixelRevision, change: change), to: session) == .ignored)
        #expect(session.snapshot == before)
    }
    #expect(try send(.sourceChanged(imageID: image(2).id, pixelRevision: image(2).pixelRevision, change: .pixelsChanged), to: session) == .none)
    #expect(session.snapshot.sourceStatus == .pixelsChanged && session.snapshot.isDirty)
}

@Test func issue1064ApprovalRechecksAfterDiscardAndSave() throws {
    let discarded = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: discarded) == .none)
    #expect(try send(.requestDeparture(.close), to: discarded) == .ask)
    let discardAttempt = try #require(try send(.discardAndProceed, to: discarded).departureAttempt)
    let twice = EditRecipe(orientation: Orientation(quarterTurns: 2))
    #expect(try send(.recipe(twice), to: discarded) == .none)
    #expect(try send(.departureCompleted(attempt: discardAttempt, replacement: nil), to: discarded) == .ask)
    #expect(discarded.snapshot.image == image(1) && discarded.snapshot.recipe == twice && discarded.snapshot.isDirty)
    #expect(try send(.cancelDeparture, to: discarded) == .abort)

    let saved = EditSessionBox(image: image(1))
    #expect(try send(.recipe(turned), to: saved) == .none)
    #expect(try send(.requestDeparture(.replace(image(2).id)), to: saved) == .ask)
    let save = try #require(try send(.saveAndProceed, to: saved).saveToken)
    #expect(saved.snapshot.isFrozen)
    #expect(try send(.recipe(twice), to: saved) == .ignored)
    let savedAttempt = try #require(try send(.saveFinished(save, success: true), to: saved).departureAttempt)
    #expect(!saved.snapshot.isDirty)
    #expect(try send(.recipe(twice), to: saved) == .none)
    #expect(try send(.departureCompleted(attempt: savedAttempt, replacement: image(2)), to: saved) == .ask)
    #expect(saved.snapshot.image == image(1) && saved.snapshot.recipe == twice && saved.snapshot.isDirty)
    let secondAttempt = try #require(try send(.discardAndProceed, to: saved).departureAttempt)
    #expect(secondAttempt != savedAttempt)
    #expect(try send(.departureCompleted(attempt: savedAttempt, replacement: image(2)), to: saved) == .ignored)
    #expect(try send(.departureCompleted(attempt: secondAttempt, replacement: image(2)), to: saved) == .none)
}

@Test func issue1064CancelledAndDuplicateDepartureCallbacks() throws {
    let session = EditSessionBox(image: image(1))
    let cancelled = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(try send(.cancelDeparture, to: session) == .abort)
    let current = try #require(try send(.requestDeparture(.replace(image(2).id)), to: session).departureAttempt)
    #expect(cancelled != current)
    #expect(try send(.departureCompleted(attempt: cancelled, replacement: image(2)), to: session) == .ignored)
    #expect(try send(.departureFailed(attempt: cancelled), to: session) == .ignored)
    #expect(try send(.departureCompleted(attempt: current, replacement: image(2)), to: session) == .none)
    #expect(try send(.departureCompleted(attempt: current, replacement: image(2)), to: session) == .ignored)
    #expect(try send(.departureFailed(attempt: current), to: session) == .ignored)

    let closing = EditSessionBox(image: image(1))
    let close = try #require(try send(.requestDeparture(.close), to: closing).departureAttempt)
    #expect(try send(.departureCompleted(attempt: close, replacement: image(2)), to: closing) == .ignored)
    #expect(try send(.departureCompleted(attempt: close, replacement: nil), to: closing) == .none)
    #expect(try send(.departureCompleted(attempt: close, replacement: nil), to: closing) == .ignored)
}

@Test func issue1064SourceEventRequiresLoadedPixelGeneration() throws {
    let newer = EditSessionImage(id: image(1).id, pixelRevision: image(2).pixelRevision,
                                 location: image(1).location)
    let session = EditSessionBox(image: newer)
    #expect(try send(.recipe(turned), to: session) == .none)
    let before = session.snapshot
    let oldRevision = image(1).pixelRevision
    for change in [EditSessionSourceChange.pixelsChanged, .moved(URL(fileURLWithPath: "/old/path.png")), .deleted, .unmounted] {
        #expect(try send(.sourceChanged(imageID: newer.id, pixelRevision: oldRevision, change: change), to: session) == .ignored)
        #expect(session.snapshot == before)
    }
    let moved = URL(fileURLWithPath: "/new/path.png")
    #expect(try send(.sourceChanged(imageID: newer.id, pixelRevision: newer.pixelRevision, change: .moved(moved)), to: session) == .none)
    #expect(session.snapshot.image.location == moved && session.snapshot.sourceStatus == .moved)
    #expect(session.snapshot.recipe == turned && session.snapshot.isDirty)
}

private extension EditSessionDecision {
    var departureAttempt: EditSessionDepartureAttempt? {
        if case let .proceed(attempt) = self { return attempt }
        return nil
    }

    var saveToken: EditSessionSaveToken? {
        if case let .save(token) = self { return token }
        return nil
    }
}
