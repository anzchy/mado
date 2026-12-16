import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
@testable import MadoInfrastructure

/// #1065 fix round 2 (EDIT-01, found by the #1065 device smoke): an image the disk cache serves keeps its source's
/// type. The payload is always the cache's own PNG, so the type must come from the source; without it the viewer
/// cannot tell the image is rotatable (`EditRecipe.isEditable`).
@Suite struct ThumbnailDiskCacheFormatTests {
    private static func jpeg(from png: URL) throws -> Data {
        let source = try #require(CGImageSourceCreateWithURL(png as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test(.timeLimit(.minutes(2)), arguments: [("png", UTType.png.identifier), ("jpg", UTType.jpeg.identifier)])
    func issue1065Fix2CachedReadKeepsSourceType(fileExtension: String, expected: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("image.\(fileExtension)")
        let png = fixture("landscape-3x2.png")
        try (fileExtension == "png" ? Data(contentsOf: png) : Self.jpeg(from: png)).write(to: file)
        let root = ItemIdentityRoot(id: AccessRootID(), url: folder)
        let pipeline = ImageIOPipeline()
        let request = try await pipeline.request(for: file, maximumPixelSize: 256, identityRoot: root)
        let decoded = try await pipeline.image(for: request)
        try #require(decoded.formatIdentifier == expected)
        let cacheDirectory = folder.appendingPathComponent("cache")
        let first = ThumbnailDiskCache(directory: cacheDirectory)
        try await first.store(decoded, for: try #require(try await first.prepare(request)))

        // A fresh process: nothing resident, the row and payload come from disk.
        let reopened = ThumbnailDiskCache(directory: cacheDirectory)
        let ticket = try #require(try await reopened.prepare(request))
        let hit = try #require(try await reopened.load(ticket))
        #expect(hit.formatIdentifier == expected, "disk hit")

        // Memory reuse revalidated against the disk row keeps the resident image's type.
        let revalidated = try #require(try await reopened.revalidateMemory(decoded, for: ticket))
        #expect(revalidated.formatIdentifier == expected, "revalidated resident")
    }
}
