import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoApplication
import MadoCore

@MainActor @Suite(.serialized) struct Issue1061SaveEditedCopyAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1061ViewerPNGCopyUsesCapturedRecipeAndPreservesSource() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let before = try Data(contentsOf: context.first)
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(!controller.session.editRecipe.isIdentity)

        let result: SaveEditedCopyResult
        do { result = try await controller.saveEditedCopy() }
        catch {
            Issue.record("Save Edited Copy unexpectedly threw: \(error)")
            return
        }
        let expected = context.folder.appendingPathComponent("a-edited.png")
        #expect(result == .saved(expected))
        let output = try #require(CGImageSourceCreateWithURL(expected as CFURL, nil))
        #expect(CGImageSourceGetType(output) as String? == UTType.png.identifier)
        let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
        #expect(image.width == 600 && image.height == 400)
        #expect(try Data(contentsOf: context.first) == before)
    }
}
