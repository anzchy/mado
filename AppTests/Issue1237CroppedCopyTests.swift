import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication

// #1237 fix2 (EDIT-08): a cropped copy through the real render, encode and write, with TIFF forced out by the limit.

/// A 400×600 PNG whose every pixel differs from its neighbours: red is x, green is y, blue mixes both.
private func issue1237GradientPNG() throws -> (data: Data, image: CGImage) {
    let context = try #require(CGContext(data: nil, width: 400, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let base = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    for y in 0..<600 {
        for x in 0..<400 {
            let pixel = base + y * context.bytesPerRow + x * 4
            pixel[0] = UInt8(x % 256); pixel[1] = UInt8(y % 256); pixel[2] = UInt8((x * 7 + y * 3) % 256); pixel[3] = 255
        }
    }
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return (data as Data, image)
}

private func issue1237RGBA(_ image: CGImage) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try #require(CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setBlendMode(.copy)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
}

@MainActor @Suite(.serialized) struct Issue1237CroppedCopyTests {
    /// Regression guard: an off-origin crop with an odd width, applied in Annotate Mode and copied with 拷贝, is
    /// written as PNG holding exactly the original's pixels inside the crop.
    @Test(.timeLimit(.minutes(3))) func issue1237CroppedCopyHoldsTheCropsPixels() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let source = try issue1237GradientPNG()
        try source.data.write(to: context.first)
        let controller = try await context.open()
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        #expect(controller.session.annotateMode?.tool == .crop)
        let crop = CGRect(x: 37, y: 53, width: 201, height: 311)
        controller.session.setPendingCrop(crop)
        #expect(controller.session.applyPendingCrop())
        // The crop's TIFF is 201×311×4 = 250,044 bytes and more: PNG only.
        controller.annotateClipboardLimit = 200_000
        context.pasteboard.clearContents()
        try context.strip().button(.copy).performClick(nil)
        try await issue1221Bounded("the cropped copy wrote the clipboard") { context.pasteboard.data(forType: .png) != nil }
        #expect(context.pasteboard.types?.first == .png)
        let data = try #require(context.pasteboard.data(forType: .png))
        let back = try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(back.width == 201 && back.height == 311)
        let expected = try #require(source.image.cropping(to: crop))
        #expect(try issue1237RGBA(back) == (try issue1237RGBA(expected)), "every pixel is the crop's")
    }
}
