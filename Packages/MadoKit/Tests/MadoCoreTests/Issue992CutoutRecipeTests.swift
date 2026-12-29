import Foundation
import Testing
@testable import MadoCore

@Test(.timeLimit(.minutes(2)))
func issue992CutoutIdentityAndUnion() throws {
    var recipe = EditRecipe()
    let first = try recipe.addCutout(top: 2, bottom: 5, sourceWidth: 4, sourceHeight: 10)
    let second = try recipe.addCutout(top: 4, bottom: 7, sourceWidth: 4, sourceHeight: 10)
    let third = try recipe.addCutout(top: 7, bottom: 8, sourceWidth: 4, sourceHeight: 10)
    #expect(recipe.cutouts == [first, second, third])
    #expect(recipe.joinedSize(sourceWidth: 4, sourceHeight: 10).height == 4)
    try recipe.removeCutout(id: second.id, sourceWidth: 4, sourceHeight: 10)
    #expect(recipe.cutouts == [first, third])
    #expect(recipe.joinedSize(sourceWidth: 4, sourceHeight: 10).height == 6)
    try recipe.removeCutout(id: first.id, sourceWidth: 4, sourceHeight: 10)
    try recipe.removeCutout(id: third.id, sourceWidth: 4, sourceHeight: 10)
    #expect(recipe.isIdentity)
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutRefusalsLeaveRecipeUntouched() throws {
    var recipe = EditRecipe()
    for (top, bottom) in [(2, 2), (5, 2), (-3, 0), (10, 12)] {
        #expect(throws: CutoutFailure.emptyOrInverted) {
            try recipe.addCutout(top: top, bottom: bottom, sourceWidth: 4, sourceHeight: 10)
        }
        #expect(recipe.isIdentity)
    }
    #expect(throws: CutoutFailure.noRowsRemaining) {
        try recipe.addCutout(top: -8, bottom: 90, sourceWidth: 4, sourceHeight: 10)
    }
    #expect(recipe.isIdentity)
    let a = try recipe.addCutout(top: -4, bottom: 4, sourceWidth: 4, sourceHeight: 10)
    #expect(a.top == 0 && a.bottom == 4)
    #expect(throws: CutoutFailure.noRowsRemaining) {
        try recipe.addCutout(top: 4, bottom: 100, sourceWidth: 4, sourceHeight: 10)
    }
    #expect(recipe.cutouts == [a])
    #expect(throws: CutoutFailure.unknownIdentity) {
        try recipe.removeCutout(id: UUID(), sourceWidth: 4, sourceHeight: 10)
    }
    #expect(recipe.cutouts == [a])
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutCropTracksKeptPixelsAndRestoredRows() throws {
    var recipe = EditRecipe(crop: CropRect(fromX: 1, fromY: 2, toX: 4, toY: 8,
                                            imageWidth: 4, imageHeight: 10))
    let cut = try recipe.addCutout(top: 3, bottom: 5, sourceWidth: 4, sourceHeight: 10)
    #expect(recipe.crop?.y == 2 && recipe.crop?.height == 4)
    try recipe.removeCutout(id: cut.id, sourceWidth: 4, sourceHeight: 10)
    #expect(recipe.crop?.y == 2 && recipe.crop?.height == 6)

    var narrower = EditRecipe(crop: CropRect(fromX: 0, fromY: 3, toX: 4, toY: 5,
                                              imageWidth: 4, imageHeight: 10))
    #expect(throws: CutoutFailure.cropWouldBeEmpty) {
        try narrower.addCutout(top: 2, bottom: 6, sourceWidth: 4, sourceHeight: 10)
    }
    #expect(narrower.cutouts.isEmpty && narrower.crop?.height == 2)
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutOrientationRules() throws {
    var recipe = EditRecipe()
    let band = try recipe.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10)
    let horizontal = try recipe.reorienting(to: recipe.orientation.flippedHorizontally(),
                                            sourceWidth: 4, sourceHeight: 10)
    #expect(horizontal.cutouts == [band])
    let vertical = try recipe.reorienting(to: recipe.orientation.flippedVertically(),
                                          sourceWidth: 4, sourceHeight: 10)
    #expect(vertical.cutouts.first?.top == 6 && vertical.cutouts.first?.bottom == 8)
    let upsideDown = try recipe.reorienting(to: Orientation(quarterTurns: 2),
                                            sourceWidth: 4, sourceHeight: 10)
    #expect(upsideDown.cutouts.first?.top == 6 && upsideDown.cutouts.first?.bottom == 8)
    #expect(throws: CutoutFailure.axesWouldSwap) {
        try recipe.reorienting(to: Orientation(quarterTurns: 1), sourceWidth: 4, sourceHeight: 10)
    }
    #expect(recipe.orientation == .up && recipe.cutouts == [band])
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutNestedIdenticalAndOneRowLeft() throws {
    var recipe = EditRecipe()
    let outer = try recipe.addCutout(top: 1, bottom: 5, sourceWidth: 4, sourceHeight: 6)
    let inner = try recipe.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 6)
    let identical = try recipe.addCutout(top: 1, bottom: 5, sourceWidth: 4, sourceHeight: 6)
    #expect(recipe.cutoutRuns().count == 1 && recipe.cutoutRuns()[0].ids.count == 3)
    try recipe.removeCutout(id: outer.id, sourceWidth: 4, sourceHeight: 6)
    #expect(recipe.joinedSize(sourceWidth: 4, sourceHeight: 6).height == 2)
    try recipe.removeCutout(id: identical.id, sourceWidth: 4, sourceHeight: 6)
    #expect(recipe.joinedSize(sourceWidth: 4, sourceHeight: 6).height == 4)
    try recipe.removeCutout(id: inner.id, sourceWidth: 4, sourceHeight: 6)
    #expect(recipe.isIdentity)

    let first = try recipe.addCutout(top: 0, bottom: 5, sourceWidth: 4, sourceHeight: 6)
    #expect(recipe.joinedSize(sourceWidth: 4, sourceHeight: 6).height == 1)
    #expect(throws: CutoutFailure.duplicateIdentity) {
        try recipe.addCutout(top: 0, bottom: 1, sourceWidth: 4, sourceHeight: 6, id: first.id)
    }
    #expect(recipe.cutouts == [first])
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutCropFollowsFlipsAndHalfTurn() throws {
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 10)
    recipe.crop = CropRect(fromX: 1, fromY: 1, toX: 3, toY: 6,
                           imageWidth: 4, imageHeight: 8)
    let horizontal = try recipe.reorienting(to: recipe.orientation.flippedHorizontally(),
                                            sourceWidth: 4, sourceHeight: 10)
    #expect(horizontal.crop?.x == 1 && horizontal.crop?.y == 1 && horizontal.crop?.height == 5)
    let vertical = try recipe.reorienting(to: recipe.orientation.flippedVertically(),
                                          sourceWidth: 4, sourceHeight: 10)
    #expect(vertical.cutouts[0].top == 6 && vertical.cutouts[0].bottom == 8)
    #expect(vertical.crop?.x == 1 && vertical.crop?.y == 2 && vertical.crop?.height == 5)
    let halfTurn = try recipe.reorienting(to: Orientation(quarterTurns: 2),
                                          sourceWidth: 4, sourceHeight: 10)
    #expect(halfTurn.crop == vertical.crop)
    #expect(halfTurn.cutouts == vertical.cutouts)
}

@Test(.timeLimit(.minutes(2)))
func issue992CropEdgeAnchorsSurviveBandRemovalOrdersAndFlip() throws {
    let original = EditRecipe(crop: CropRect(fromX: 1, fromY: 2, toX: 4, toY: 8,
                                             imageWidth: 4, imageHeight: 10))
    for bands in [[(2, 3)], [(7, 8)], [(1, 4)], [(6, 9)],
                  [(0, 2)], [(8, 10)], [(1, 4), (6, 9), (2, 3)]] {
        for order in [Array(bands.indices), Array(bands.indices.reversed())] {
            var recipe = original
            var ids: [UUID] = []
            for (top, bottom) in bands {
                ids.append(try recipe.addCutout(top: top, bottom: bottom,
                                                 sourceWidth: 4, sourceHeight: 10).id)
            }
            for index in order {
                try recipe.removeCutout(id: ids[index], sourceWidth: 4, sourceHeight: 10)
            }
            #expect(recipe == original)
        }
    }
    var afterCutout = EditRecipe()
    let band = try afterCutout.addCutout(top: 1, bottom: 3, sourceWidth: 4, sourceHeight: 10)
    afterCutout.crop = CropRect(fromX: 0, fromY: 2, toX: 4, toY: 6,
                                imageWidth: 4, imageHeight: 8)
    let shown = afterCutout.crop
    let flipped = try afterCutout.reorienting(to: afterCutout.orientation.flippedVertically(),
                                              sourceWidth: 4, sourceHeight: 10)
    var restored = try flipped.reorienting(to: .up, sourceWidth: 4, sourceHeight: 10)
    #expect(restored == afterCutout)
    try restored.removeCutout(id: band.id, sourceWidth: 4, sourceHeight: 10)
    #expect(restored.crop?.y == 4)
    #expect(restored.crop?.height == shown?.height)
}

@Test(.timeLimit(.minutes(2)))
func issue992CropRestoresAfterEveryThreeBandRemovalOrder() throws {
    let initial = EditRecipe(crop: CropRect(fromX: 1, fromY: 2, toX: 4, toY: 8,
                                            imageWidth: 4, imageHeight: 10))
    let bands = [(1, 4), (6, 9), (2, 3)]
    for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
        var recipe = initial
        let ids = try bands.map { top, bottom in
            try recipe.addCutout(top: top, bottom: bottom, sourceWidth: 4, sourceHeight: 10).id
        }
        for index in order { try recipe.removeCutout(id: ids[index], sourceWidth: 4, sourceHeight: 10) }
        #expect(recipe == initial)
    }
}
