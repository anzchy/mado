import AppKit
import Testing
import MadoApplication
import MadoCore

/// #1065 WI-2 (P5-07, EDIT-06): the viewer window owns one Edit Session over the shown image. Its dirty state drives
/// the system edited dot; ⌘S Save Copy moves the saved checkpoint, and another image starts a clean session.
@MainActor @Suite(.serialized) struct Issue1065EditSessionAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1065EditedDotFollowsRecipeAndSaveCopy() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        #expect(controller.editSessionSnapshot?.isDirty == false)
        #expect(controller.editSessionSnapshot?.image.location == context.first)
        #expect(!window.isDocumentEdited)
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(controller.editState.session?.unsavedParts == [.recipe])
        try await waitUntil("edited dot after a rotation", timeout: .seconds(10)) { window.isDocumentEdited }
        // Four quarter turns are the original again: clean, no dot.
        for _ in 0..<3 { controller.rotate(.right, actionName: "Rotate Right") }
        #expect(controller.editSessionSnapshot?.isDirty == false)
        try await waitUntil("no dot after four turns", timeout: .seconds(10)) { !window.isDocumentEdited }
        controller.rotate(.right, actionName: "Rotate Right")
        try await waitUntil("dot again", timeout: .seconds(10)) { window.isDocumentEdited }
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }
        controller.requestSaveEditedCopy()
        let saved = await controller.editedCopyTask?.value
        #expect(saved == .saved(context.folder.appendingPathComponent("a-edited.png")))
        try await waitUntil("Save Copy clears the dot", timeout: .seconds(10)) { !window.isDocumentEdited }
        #expect(controller.editSessionSnapshot?.isDirty == false)
        #expect(feedback.count == 1)
        // Undo goes back to the original, which differs from the saved copy: the dot returns.
        window.undoManager?.undo()
        #expect(controller.session.editRecipe.isIdentity)
        try await waitUntil("dot after Undo past the saved copy", timeout: .seconds(10)) { window.isDocumentEdited }
        #expect(controller.editState.session?.unsavedParts == [.recipe])
    }

    @Test(.timeLimit(.minutes(3))) func issue1065EditedDotFollowsUnsavedMarks() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.enterAnnotateMode()
        #expect(controller.editSessionSnapshot?.isDirty == false, "entering Annotate Mode changes nothing")
        context.mark()
        #expect(controller.editState.session?.unsavedParts == [.annotations])
        try await waitUntil("dot for an unsaved mark", timeout: .seconds(10)) { window.isDocumentEdited }
        controller.saveAnnotatedCopy()
        try await waitUntil("annotated copy saved", timeout: .seconds(60)) { context.ui.saved.count == 1 }
        try await waitUntil("saved marks clear the dot", timeout: .seconds(10)) { !window.isDocumentEdited }
        #expect(controller.editSessionSnapshot?.isDirty == false)
        #expect(controller.session.isAnnotating, "⌘S stays in Annotate Mode")
    }

    @Test(.timeLimit(.minutes(3))) func issue1065AnotherImageStartsACleanSession() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        let first = try #require(controller.editSessionSnapshot)
        #expect(first.isDirty)
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && controller.session.imageLoader.fileURL == context.second
        }
        let second = try #require(controller.editSessionSnapshot)
        #expect(second.image.location == context.second)
        #expect(second.image.pixelRevision != first.image.pixelRevision)
        #expect(!second.isDirty && second.recipe.isIdentity)
        try await waitUntil("no dot on the new image", timeout: .seconds(10)) { !window.isDocumentEdited }
    }
}
