import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

private enum RecognitionInputRenderFailure: Error { case forced }

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050RecognitionInputTracksInstalledRecipeAndSourceIdentity() async throws {
    let scene = StatesScene(width: 400)
    defer { scene.window.close() }
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
    let shownKey = try #require(scene.session.imageLoader.presented?.key)
    let identity = try #require(scene.canvas.currentRecognitionInput)
    #expect(identity.recipe == .identity)
    #expect(identity.sourcePixelSize == CGSize(width: 512, height: 512))
    #expect(identity.decodedPixelSize == CGSize(width: 512, height: 1))
    #expect(scene.canvas.recognitionInputIsCurrent(identity))

    scene.canvas.setFrameSize(CGSize(width: 520, height: 430))
    scene.canvas.magnify(by: 0.2, at: CGPoint(x: 120, y: 100))
    #expect(scene.canvas.recognitionInputIsCurrent(identity), "viewport changes keep the same content")

    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
        recipe: EditRecipe(orientation: Orientation(quarterTurns: 1)))
    scene.canvas.refreshEditRecipe()
    #expect(scene.canvas.currentRecognitionInput == nil, "old pixels cannot authorize a pending recipe")
    await scene.canvas.waitForRecipeRenders()
    let rotated = try #require(scene.canvas.currentRecognitionInput)
    #expect(rotated.recipe.orientation == Orientation(quarterTurns: 1))
    #expect(!scene.canvas.recognitionInputIsCurrent(identity))
    #expect(scene.canvas.recognitionInputIsCurrent(rotated))

    let image = try #require(scene.canvas.backdropFrame.image)
    scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 512, height: 512),
        formatIdentifier: "public.png", revision: shownKey.revision, itemID: .ephemeral(UUID())))
    await scene.canvas.waitForRecipeRenders()
    #expect(scene.canvas.currentRecognitionInput == nil, "a different item cannot borrow the shown key")
    scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 512, height: 512),
        formatIdentifier: "public.png", revision: FileRevision(byteCount: 3, modificationDate: nil),
        itemID: shownKey.itemID))
    await scene.canvas.waitForRecipeRenders()
    #expect(scene.canvas.currentRecognitionInput == nil, "a different revision cannot borrow the shown key")

    scene.canvas.recipeRenderFailed = { _ in }
    scene.canvas.renderRecipe = { _, _ in throw RecognitionInputRenderFailure.forced }
    scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 512, height: 512),
        formatIdentifier: "public.png", revision: shownKey.revision, itemID: shownKey.itemID))
    await scene.canvas.waitForRecipeRenders()
    #expect(scene.canvas.backdropFrame.image != nil)
    #expect(scene.canvas.currentRecognitionInput == nil, "decoded fallback cannot authorize the recipe")
    scene.canvas.renderRecipe = EditRecipeRenderer.render
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    let recovered = try #require(scene.canvas.currentRecognitionInput)
    #expect(recovered.recipe == rotated.recipe)
    #expect(scene.canvas.recognitionInputIsCurrent(recovered))
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue993Fix1RecognitionInputEpochSurvivesModeAndCropDraftRoundTrips() async throws {
    let scene = StatesScene(width: 400)
    defer { scene.window.close() }
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/fix1.png"), pipeline: pipeline, leases: leases)?.value
    let beforeMode = try #require(scene.canvas.currentRecognitionInput)
    scene.session.enterAnnotateMode()
    #expect(scene.session.isAnnotating)
    #expect(scene.canvas.currentRecognitionInput == nil)
    #expect(scene.session.requestLeaveAnnotateMode(.escape) == .proceed)
    #expect(!scene.canvas.recognitionInputIsCurrent(beforeMode))

    let beforeCrop = try #require(scene.canvas.currentRecognitionInput)
    #expect(scene.session.beginCrop(sourceWidth: 512, sourceHeight: 512))
    #expect(scene.canvas.currentRecognitionInput == nil)
    scene.session.cancelCrop()
    #expect(!scene.canvas.recognitionInputIsCurrent(beforeCrop))
    #expect(scene.canvas.currentRecognitionInput != nil)
}
