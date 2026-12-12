import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
import MadoInfrastructure

private actor Issue1060OperationLeases: AccessLeasing {
    let resolvedFile: URL?
    var fail = false
    private var acquired = 0
    private var released = 0
    init(resolvedFile: URL? = nil) { self.resolvedFile = resolvedFile }
    func failNext() { fail = true }
    func counts() -> (Int, Int) { (acquired, released) }
    func acquire(_ request: AccessRequest) async throws -> AccessLease {
        if fail { throw FileAccessError.startFailed }
        acquired += 1
        switch request {
        case .root(let id, let file):
            return AccessLease(url: file.deletingLastPathComponent(), rootID: id)
        case .fileGrant(let file):
            let resolved = resolvedFile ?? file
            return AccessLease(url: resolved, rootID: nil, resolvedFileURL: resolved)
        }
    }
    func release(_ lease: AccessLease) async { released += 1 }
}

private struct Issue1060FailingEngine: ExportEngine {
    func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        .init(defaultFormat: .png, originalDimensions: .init(width: 4, height: 2))
    }
    func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int { 1 }
    func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        throw ExportEngineError.encodeFailed
    }
}

private struct Issue1060OperationFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1060-operation-\(UUID())")
    let source: URL
    let target: URL
    init(type: UTType = .png) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = folder.appendingPathComponent(type == .jpeg ? "source.jpg" : "source.png")
        target = folder.appendingPathComponent(type == .jpeg ? "output.jpg" : "output.png")
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let row: [UInt8] = [255, 0, 0, 255, 255, 0, 0, 255,
                            0, 0, 255, 255, 0, 0, 255, 255]
        let literalRGBA = Data(row + row)
        let provider = try #require(CGDataProvider(data: literalRGBA as CFData))
        let image = try #require(CGImage(width: 4, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: 16, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(source as CFURL, type.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 42.5, kCGImagePropertyGPSLatitudeRef: "N"]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
    func cleanup() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor private func issue1060Accepted(source: URL, target: URL) throws -> ExportSaveSelection {
    let binding = ExportSavePanelBinding(source: source)
    binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
    try binding.validate(target)
    return try #require(try binding.complete(response: .OK, selectedURL: target))
}

private func issue1060Pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Array(bytes[((y * image.width + x) * 4)..<((y * image.width + x) * 4 + 4)])
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationInspectAndEstimateUseResolvedGrantAndRelease() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    let originalGrant = f.folder.appendingPathComponent("moved-original.png")
    let leases = Issue1060OperationLeases(resolvedFile: f.source)
    let operation = ViewerExportOperation(leases: leases)
    let recipe = EditRecipe(orientation: .init(quarterTurns: 1))
    let model = try await operation.prepare(source: originalGrant, recipe: recipe, access: .fileGrant(originalGrant))
    #expect(model.source == originalGrant)
    #expect(model.inspection.originalDimensions == .init(width: 2, height: 4))
    #expect(model.format == .png)
    model.chooseFormat(.jpeg)
    model.chooseSize(.percent50)
    let options = try model.selectedOptions()
    let bytes = try await operation.estimate(source: originalGrant, recipe: recipe, options: options,
                                             access: .fileGrant(originalGrant))
    #expect(bytes > 0)
    model.close()
    while model.activeEstimateCount > 0 { await Task.yield() }
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
    model.close()
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationWritesCapturedLosslessPixelsAndKeepsSource() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    let before = try Data(contentsOf: f.source)
    let reopenedSource = try #require(CGImageSourceCreateWithURL(f.source as CFURL, nil))
    let sourceImage = try #require(CGImageSourceCreateImageAtIndex(reopenedSource, 0, nil))
    #expect(try issue1060Pixel(sourceImage, x: 0, y: 0) == [255, 0, 0, 255])
    #expect(try issue1060Pixel(sourceImage, x: 3, y: 0) == [0, 0, 255, 255])
    let leases = Issue1060OperationLeases()
    let operation = ViewerExportOperation(leases: leases, chooser: { source, _ in
        let counts = await leases.counts()
        #expect(counts.0 > counts.1, "source scope spans native choice")
        return try issue1060Accepted(source: source, target: f.target)
    })
    let model = try await operation.prepare(source: f.source,
        recipe: EditRecipe(orientation: .init(quarterTurns: 0, isMirrored: true)), access: .fileGrant(f.source))
    let submitted = try model.submit()
    let saved = try await operation.run(submitted, access: .fileGrant(f.source))
    #expect(saved == f.target)
    #expect(try Data(contentsOf: f.source) == before)
    let output = try #require(CGImageSourceCreateWithURL(f.target as CFURL, nil))
    #expect(CGImageSourceGetType(output) as String? == UTType.png.identifier)
    let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
    #expect(image.width == 4 && image.height == 2)
    let left = try issue1060Pixel(image, x: 0, y: 0)
    let right = try issue1060Pixel(image, x: 3, y: 0)
    #expect(left == [0, 0, 255, 255], "literal left pixel is blue after the mirror")
    #expect(right == [255, 0, 0, 255], "literal right pixel is red after the mirror")
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationAppliesChosenJPEGSizeQualityAndGPSPolicy() async throws {
    let f = try Issue1060OperationFixture(type: .jpeg)
    defer { f.cleanup() }
    let before = try Data(contentsOf: f.source)
    let leases = Issue1060OperationLeases()
    let operation = ViewerExportOperation(leases: leases, chooser: { source, _ in
        try issue1060Accepted(source: source, target: f.target)
    })
    let model = try await operation.prepare(source: f.source, recipe: .identity, access: .fileGrant(f.source))
    model.chooseSize(.percent50)
    model.chooseJPEGQuality(25)
    model.chooseMetadata(.removeGPS)
    let submitted = try model.submit()
    #expect(submitted.options.size == .percent50 && submitted.options.jpegQuality == 25)
    #expect(try await operation.run(submitted, access: .fileGrant(f.source)) == f.target)
    let output = try #require(CGImageSourceCreateWithURL(f.target as CFURL, nil))
    #expect(CGImageSourceGetType(output) as String? == UTType.jpeg.identifier)
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
    #expect(properties[kCGImagePropertyPixelWidth] as? Int == 2)
    #expect(properties[kCGImagePropertyPixelHeight] as? Int == 1)
    #expect(properties[kCGImagePropertyGPSDictionary] == nil)
    #expect(try Data(contentsOf: f.source) == before)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationCanceledDestinationDoesNotEncodeOrWrite() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    let leases = Issue1060OperationLeases()
    let operation = ViewerExportOperation(leases: leases, engine: Issue1060FailingEngine(), chooser: { _, _ in nil })
    let submitted = ExportSubmission(source: f.source, recipe: .identity, options: try .init(format: .png))
    #expect(try await operation.run(submitted, access: .fileGrant(f.source)) == nil)
    #expect(!FileManager.default.fileExists(atPath: f.target.path))
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationRejectsTargetSwitchedAfterNativeChoice() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    try Data("old-target".utf8).write(to: f.target)
    let old = f.folder.appendingPathComponent("held.png")
    let leases = Issue1060OperationLeases()
    let operation = ViewerExportOperation(leases: leases, chooser: { source, _ in
        let selected = try issue1060Accepted(source: source, target: f.target)
        try FileManager.default.moveItem(at: f.target, to: old)
        try Data("new-target".utf8).write(to: f.target)
        return selected
    })
    let submitted = ExportSubmission(source: f.source, recipe: .identity, options: try .init(format: .png))
    await #expect(throws: ViewerExportOperationError.writeFailed(.targetChanged)) {
        try await operation.run(submitted, access: .fileGrant(f.source))
    }
    try #require(FileManager.default.fileExists(atPath: old.path), "the chooser retained the original target")
    #expect(try Data(contentsOf: old) == Data("old-target".utf8))
    #expect(try Data(contentsOf: f.target) == Data("new-target".utf8))
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationFailureBoundariesPreserveExistingTarget() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    try Data("old-target".utf8).write(to: f.target)
    let before = try Data(contentsOf: f.source)
    let submitted = ExportSubmission(source: f.source, recipe: .identity, options: try .init(format: .png))
    let denied = Issue1060OperationLeases()
    await denied.failNext()
    let noAccess = ViewerExportOperation(leases: denied, chooser: { _, _ in
        Issue.record("chooser must not run without a source lease")
        return nil
    })
    await #expect(throws: ViewerExportOperationError.accessLost) {
        try await noAccess.run(submitted, access: .fileGrant(f.source))
    }
    let leases = Issue1060OperationLeases()
    let badEncode = ViewerExportOperation(leases: leases, engine: Issue1060FailingEngine(), chooser: { source, _ in
        try issue1060Accepted(source: source, target: f.target)
    })
    await #expect(throws: ViewerExportOperationError.encodeFailed(.encodeFailed)) {
        try await badEncode.run(submitted, access: .fileGrant(f.source))
    }
    let failingWriter = ExportWriter(leases: leases) { step, _ in
        if step == .write { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) }
    }
    let badWrite = ViewerExportOperation(leases: leases, writer: failingWriter, chooser: { source, _ in
        try issue1060Accepted(source: source, target: f.target)
    })
    await #expect(throws: ViewerExportOperationError.writeFailed(.writeFailed)) {
        try await badWrite.run(submitted, access: .fileGrant(f.source))
    }
    #expect(try Data(contentsOf: f.target) == Data("old-target".utf8))
    #expect(try Data(contentsOf: f.source) == before)
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationRootLeaseInspectsFileNotFolder() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    let leases = Issue1060OperationLeases()
    let operation = ViewerExportOperation(leases: leases)
    let root = AccessRootID()
    let model = try await operation.prepare(source: f.source, recipe: .identity,
                                            access: .root(root, file: f.source))
    #expect(model.inspection.originalDimensions == .init(width: 4, height: 2))
    #expect(model.format == .png)
    model.close()
    let counts = await leases.counts()
    #expect(counts.0 == 1 && counts.1 == 1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationWriterRejectsSwapDuringCommitBoundary() async throws {
    let f = try Issue1060OperationFixture()
    defer { f.cleanup() }
    let before = try Data(contentsOf: f.source)
    try Data("old-target".utf8).write(to: f.target)
    let held = f.folder.appendingPathComponent("held-during-write.png")
    let target = f.target
    let leases = Issue1060OperationLeases()
    let writer = ExportWriter(leases: leases) { step, _ in
        if step == .move {
            try FileManager.default.moveItem(at: target, to: held)
            try Data("arrived-during-write".utf8).write(to: target)
        }
    }
    let operation = ViewerExportOperation(leases: leases, writer: writer, chooser: { source, _ in
        try issue1060Accepted(source: source, target: f.target)
    })
    let submitted = ExportSubmission(source: f.source, recipe: .identity, options: try .init(format: .png))
    await #expect(throws: ViewerExportOperationError.writeFailed(.targetChanged)) {
        try await operation.run(submitted, access: .fileGrant(f.source))
    }
    try #require(FileManager.default.fileExists(atPath: held.path))
    #expect(try Data(contentsOf: held) == Data("old-target".utf8))
    #expect(try Data(contentsOf: f.target) == Data("arrived-during-write".utf8))
    #expect(try Data(contentsOf: f.source) == before)
    let counts = await leases.counts()
    #expect(counts.0 == counts.1)
}

@Test(.timeLimit(.minutes(1))) @MainActor func issue1060OperationUsesCapturedSourceAfterViewerSelectionChanges() async throws {
    let first = try Issue1060OperationFixture()
    defer { first.cleanup() }
    let other = try Issue1060OperationFixture(type: .jpeg)
    defer { other.cleanup() }
    let leases = Issue1060OperationLeases()
    var currentViewerURL = first.source
    let operation = ViewerExportOperation(leases: leases, chooser: { source, _ in
        currentViewerURL = other.source
        return try issue1060Accepted(source: source, target: first.target)
    })
    let model = try await operation.prepare(source: first.source, recipe: .identity, access: .fileGrant(first.source))
    let submitted = try model.submit()
    #expect(try await operation.run(submitted, access: .fileGrant(first.source)) == first.target)
    #expect(currentViewerURL == other.source)
    let output = try #require(CGImageSourceCreateWithURL(first.target as CFURL, nil))
    #expect(CGImageSourceGetType(output) as String? == UTType.png.identifier)
    let image = try #require(CGImageSourceCreateImageAtIndex(output, 0, nil))
    #expect(try issue1060Pixel(image, x: 0, y: 0) == [255, 0, 0, 255])
    #expect(try issue1060Pixel(image, x: 3, y: 0) == [0, 0, 255, 255])
}
