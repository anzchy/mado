import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
import MadoApplication
@testable import MadoInfrastructure

// #1058 / P5-04-WI-1 / EDIT-03. All assertions inspect the public payload and independently decoded bytes.

private struct ExportFixture {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mado-export-\(UUID().uuidString)")
    var source: URL { folder.appendingPathComponent("source.jpg") }

    init(width: Int = 7, height: Int = 5, type: UTType = .jpeg, alpha: Bool = false,
         properties: [CFString: Any] = [:], xmpGPS: Bool = false, embedThumbnail: Bool = false,
         pattern: Bool = false, colorSpace: CGColorSpace? = nil, xmp: String? = nil) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if pattern {
            let swatches: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0)]
            for row in 0..<2 { for column in 0..<2 {
                let (r, g, b) = swatches[row * 2 + column]
                context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
                context.fill(CGRect(x: column * width / 2, y: row * height / 2,
                                    width: width / 2 + 1, height: height / 2 + 1))
            } }
        }
        if alpha {
            context.clear(CGRect(x: 0, y: 0, width: width / 2, height: height))
            context.clear(CGRect(x: width / 2, y: 0, width: max(4, width / 8), height: height))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
            context.fill(CGRect(x: width / 2, y: 0, width: max(4, width / 8), height: height))
        }
        let image = try #require(context.makeImage())
        let path = folder.appendingPathComponent("source.\(type.preferredFilenameExtension ?? "img")")
        let destination = try #require(CGImageDestinationCreateWithURL(path as CFURL, type.identifier as CFString, 1, nil))
        var tags = properties
        if embedThumbnail { tags[kCGImageDestinationEmbedThumbnail] = true }
        if type == .png, let xmp,
           let metadata = CGImageMetadataCreateFromXMPData(Data(xmp.utf8) as CFData) {
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, tags as CFDictionary)
        } else { CGImageDestinationAddImage(destination, image, tags as CFDictionary) }
        try #require(CGImageDestinationFinalize(destination))
        try FileManager.default.moveItem(at: path, to: source)
        if xmpGPS || (type == .jpeg && xmp != nil) {
            // A literal standard JPEG XMP APP1 packet keeps GPS separate from the EXIF GPS IFD.
            let xml = xmp ?? """
                <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:exif="http://ns.adobe.com/exif/1.0/" exif:GPSLatitude="31,15.0N"/></rdf:RDF></x:xmpmeta>
                """
            let packet = Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Data(xml.utf8)
            let length = UInt16(packet.count + 2)
            var bytes = try Data(contentsOf: source)
            bytes.insert(contentsOf: Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)]) + packet, at: 2)
            try bytes.write(to: source)
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: folder) }
}

@Test(.timeLimit(.minutes(2))) func issue1058OversizedXMPIsPreserved() throws {
    let description = String(repeating: "Z", count: 1_000_000)
    let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:exif="http://ns.adobe.com/exif/1.0/" dc:description="\(description)" exif:GPSLatitude="31,15.0N"/></rdf:RDF></x:xmpmeta>
        """
    let fixture = try ExportFixture(type: .png, xmp: xml)
    defer { fixture.cleanup() }
    let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let original = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let sourceXMP = try #require(CGImageMetadataCreateXMPData(original, nil)) as Data
    #expect(sourceXMP.count > 65_533)
    #expect(sourceXMP.range(of: Data(description.utf8)) != nil)
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll] {
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: .jpeg, metadata: policy))
        let (pixels, properties, _) = try reopened(encoded)
        #expect(pixels.width == 7 && pixels.height == 5)
        #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
        let output = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(output, 0, nil))
        let packet = try #require(CGImageMetadataCreateXMPData(metadata, nil)) as Data
        #expect(packet.range(of: Data(description.utf8)) != nil, "complete 1 MB description survives JPEG encoding")
        #expect((packet.range(of: Data("GPSLatitude".utf8)) != nil) == (policy == .keepAll))
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058LargeOrientedJPEGMetadataAfterResize() throws {
    let description = String(repeating: "Q", count: 1_000_000)
    let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" dc:description="\(description)" exif:GPSLatitude="31,15.0N" aux:ImageWidth="63" aux:ImageHeight="45"/></rdf:RDF></x:xmpmeta>
        """
    let fixture = try ExportFixture(width: 63, height: 45, type: .png,
        properties: [kCGImagePropertyOrientation: 6], xmp: xml)
    defer { fixture.cleanup() }
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll, .removeAll] {
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: .jpeg, size: .percent75, metadata: policy))
        let (pixels, properties, _) = try reopened(encoded)
        #expect(pixels.width == 34 && pixels.height == 47)
        #expect((properties[kCGImagePropertyOrientation] as? Int) == 1 ||
                (policy == .removeAll && properties[kCGImagePropertyOrientation] == nil))
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == pixels.width)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == pixels.height)
        let output = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        let metadata = CGImageSourceCopyMetadataAtIndex(output, 0, nil)
        let packet = metadata.flatMap { CGImageMetadataCreateXMPData($0, nil) as Data? } ?? Data()
        #expect((packet.range(of: Data(description.utf8)) != nil) == (policy != .removeAll))
        #expect((packet.range(of: Data("GPSLatitude".utf8)) != nil) == (policy == .keepAll))
        #expect(packet.range(of: Data("aux:ImageWidth".utf8)) == nil)
        #expect(packet.range(of: Data("aux:ImageHeight".utf8)) == nil)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058OrientedXMPHasNoStaleTechnicalTags() throws {
    let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" xmlns:dc="http://purl.org/dc/elements/1.1/" tiff:Orientation="6" tiff:ImageWidth="63" tiff:ImageLength="45" exif:PixelXDimension="63" exif:PixelYDimension="45" aux:ImageWidth="63" aux:ImageHeight="45" dc:description="Retain this caption"/></rdf:RDF></x:xmpmeta>
        """
    let fixture = try ExportFixture(width: 63, height: 45,
        properties: [kCGImagePropertyOrientation: 6], pattern: true, xmp: xml)
    defer { fixture.cleanup() }
    let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let sourceXMP = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let originalPacket = try #require(CGImageMetadataCreateXMPData(sourceXMP, nil)) as Data
    #expect(originalPacket.range(of: Data("PixelXDimension".utf8)) != nil)
    #expect(originalPacket.range(of: Data("aux:ImageWidth".utf8)) != nil)
    #expect(try ExportEncoder().inspect(source: fixture.source, recipe: .identity).originalDimensions
            == .init(width: 45, height: 63))
    for size in [ExportSize.original, .percent75] {
        for policy in [ExportMetadataPolicy.removeGPS, .keepAll] {
            let encoded = try ExportEncoder().encode(source: fixture.source,
                recipe: EditRecipe(orientation: .up),
                options: ExportOptions(format: .jpeg, size: size, metadata: policy))
            let signature = [UInt8]("http://ns.adobe.com/xap/1.0/\0".utf8)
            let bytes = [UInt8](encoded.data)
            let packetCount = (0..<(bytes.count - signature.count)).filter {
                bytes[$0..<($0 + signature.count)].elementsEqual(signature)
            }.count
            #expect(packetCount == 1, "output must not duplicate standard XMP APP1")
            let (pixels, properties, _) = try reopened(encoded)
            #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
            #expect(pixels.width == encoded.dimensions.width && pixels.height == encoded.dimensions.height)
            let outputSource = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
            let metadata = try #require(CGImageSourceCopyMetadataAtIndex(outputSource, 0, nil))
            let packet = try #require(CGImageMetadataCreateXMPData(metadata, nil)) as Data
            let text = String(decoding: packet, as: UTF8.self)
            #expect(text.contains("Retain this caption"))
            for (tag, expected) in [("tiff:Orientation", 1), ("tiff:ImageWidth", pixels.width),
                                    ("tiff:ImageLength", pixels.height),
                                    ("exif:PixelXDimension", pixels.width),
                                    ("exif:PixelYDimension", pixels.height),
                                    ("aux:ImageWidth", pixels.width),
                                    ("aux:ImageHeight", pixels.height)] {
                let pattern = "<\(tag)>\\s*([0-9]+)\\s*</\(tag)>"
                if let match = try NSRegularExpression(pattern: pattern)
                    .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
                    let valueRange = try #require(Range(match.range(at: 1), in: text))
                    #expect(Int(text[valueRange]) == expected)
                }
            }
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058PNGReopensWithCurrentMetadata() throws {
    let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:tiff="http://ns.adobe.com/tiff/1.0/" xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" tiff:Orientation="6" aux:ImageWidth="63" aux:ImageHeight="45" exif:GPSLatitude="31,15.0N" dc:description="PNG retained caption"/></rdf:RDF></x:xmpmeta>
        """
    let fixture = try ExportFixture(width: 63, height: 45, type: .png,
        properties: [kCGImagePropertyOrientation: 6], pattern: true, xmp: xml)
    defer { fixture.cleanup() }
    let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let sourceMetadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let sourcePacket = try #require(CGImageMetadataCreateXMPData(sourceMetadata, nil)) as Data
    #expect(sourcePacket.range(of: Data("PNG retained caption".utf8)) != nil)
    #expect(sourcePacket.range(of: Data("GPSLatitude".utf8)) != nil)
    let oriented = try ExportEncoder().inspect(source: fixture.source, recipe: .identity).originalDimensions
    #expect(oriented == .init(width: 45, height: 63))
    let upright = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 63,
    ] as CFDictionary))
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll, .removeAll] {
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: .png, size: .percent75, metadata: policy))
        let (pixels, properties, type) = try reopened(encoded)
        #expect(type == UTType.png.identifier)
        #expect(pixels.width == 34 && pixels.height == 47)
        #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == pixels.width)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == pixels.height)
        for (x, y) in [(8, 10), (25, 10), (8, 35), (25, 35)] {
            let got = try pixel(pixels, x: x, y: y)
            let want = try pixel(upright, x: x * upright.width / pixels.width,
                y: y * upright.height / pixels.height)
            #expect(zip(got.prefix(3), want.prefix(3)).allSatisfy { abs(Int($0.0) - Int($0.1)) < 35 })
        }
        let output = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        let outputMetadata = CGImageSourceCopyMetadataAtIndex(output, 0, nil)
        let packet = outputMetadata.flatMap { CGImageMetadataCreateXMPData($0, nil) as Data? } ?? Data()
        let text = String(decoding: packet, as: UTF8.self)
        let marker = [UInt8]("XML:com.adobe.xmp".utf8)
        let bytes = [UInt8](encoded.data)
        let markerCount = (0..<(bytes.count - marker.count)).filter {
            bytes[$0..<($0 + marker.count)].elementsEqual(marker)
        }.count
        #expect(markerCount == (policy == .removeAll ? 0 : 1), "PNG writes one XMP chunk")
        #expect(text.contains("PNG retained caption") == (policy != .removeAll))
        #expect(text.contains("GPSLatitude") == (policy == .keepAll))
        #expect(!text.contains("aux:ImageWidth") && !text.contains("aux:ImageHeight"))
        #expect(!text.contains("<tiff:Orientation>6</tiff:Orientation>"))
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058JPEGHasOneRetainedXMPPacket() throws {
    let fixture = try ExportFixture(xmpGPS: true)
    defer { fixture.cleanup() }
    let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
        options: ExportOptions(format: .jpeg, metadata: .keepAll))
    let signature = [UInt8]("http://ns.adobe.com/xap/1.0/\0".utf8)
    let bytes = [UInt8](encoded.data)
    let packets = (0..<(bytes.count - signature.count)).filter {
        bytes[$0..<($0 + signature.count)].elementsEqual(signature)
    }.count
    #expect(packets == 1)
    let source = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
    let metadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let xmp = try #require(CGImageMetadataCreateXMPData(metadata, nil)) as Data
    #expect(xmp.range(of: Data("GPSLatitude".utf8)) != nil)
}

@Test(.timeLimit(.minutes(2))) func issue1058JPEGProfileMatchesDecodedPixels() throws {
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let fixture = try ExportFixture(width: 40, height: 30, type: .png, pattern: true, colorSpace: p3)
    defer { fixture.cleanup() }
    let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let original = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let profile = try #require(original.colorSpace?.copyICCData()) as Data
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll, .removeAll] {
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: .jpeg, jpegQuality: 100, metadata: policy))
        let decoded = try reopened(encoded).0
        #expect((try #require(decoded.colorSpace?.copyICCData()) as Data) == profile)
        for (x, y) in [(10, 8), (30, 8), (10, 23), (30, 23)] {
            let got = try pixel(decoded, x: x, y: y)
            let want = try pixel(original, x: x, y: y)
            #expect(zip(got.prefix(3), want.prefix(3)).allSatisfy { abs(Int($0.0) - Int($0.1)) < 30 })
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058StaleXMPPreviewIsRemoved() throws {
    let xml = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" xmlns:dc="http://purl.org/dc/elements/1.1/" aux:Preview="old preview pixels" dc:description="Keep caption"/></rdf:RDF></x:xmpmeta>
        """
    let fixture = try ExportFixture(width: 17, height: 11, xmp: xml)
    defer { fixture.cleanup() }
    let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let original = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
    let originalXMP = try #require(CGImageMetadataCreateXMPData(original, nil)) as Data
    #expect(originalXMP.range(of: Data("old preview pixels".utf8)) != nil)
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll] {
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: .jpeg, metadata: policy))
        let decoded = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(decoded, 0, nil))
        let packet = try #require(CGImageMetadataCreateXMPData(metadata, nil)) as Data
        #expect(packet.range(of: Data("Keep caption".utf8)) != nil)
        #expect(packet.range(of: Data("old preview pixels".utf8)) == nil)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058HEICAndWebPDefaultFormatWhenReadable() throws {
    let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
    for identifier in ["public.heic"] where supported.contains(identifier) {
        let type = try #require(UTType(identifier))
        let fixture = try ExportFixture(width: 13, height: 9, type: type)
        defer { fixture.cleanup() }
        let inspection = try ExportEncoder().inspect(source: fixture.source, recipe: .identity)
        #expect(inspection.originalDimensions == .init(width: 13, height: 9))
        #expect(inspection.defaultFormat == .jpeg)
        let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
            options: ExportOptions(format: inspection.defaultFormat))
        #expect(try reopened(encoded).2 == UTType.jpeg.identifier)
    }
    let readable = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
    if readable.contains("org.webmproject.webp") {
        // A real one-pixel RIFF/WebP file; ImageIO on this machine reads WebP but cannot write it.
        let webp = try #require(Data(base64Encoded:
            "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mado-export-webp-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.webp")
        try webp.write(to: source)
        let inspection = try ExportEncoder().inspect(source: source, recipe: .identity)
        #expect(inspection.originalDimensions == .init(width: 1, height: 1))
        #expect(inspection.defaultFormat == .jpeg)
        let encoded = try ExportEncoder().encode(source: source, recipe: .identity,
            options: ExportOptions(format: inspection.defaultFormat))
        #expect(try reopened(encoded).2 == UTType.jpeg.identifier)
    }
}

private func reopened(_ payload: EncodedExport) throws -> (CGImage, [CFString: Any], String) {
    let source = try #require(CGImageSourceCreateWithData(payload.data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (image, properties, try #require(CGImageSourceGetType(source) as String?))
}

private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Array(bytes[((y * image.width + x) * 4)..<((y * image.width + x) * 4 + 4)])
}

private func jpegStarts(_ data: Data) -> Int {
    let bytes = [UInt8](data)
    return (0..<max(0, bytes.count - 2)).filter {
        bytes[$0] == 0xFF && bytes[$0 + 1] == 0xD8 && bytes[$0 + 2] == 0xFF
    }.count
}

@Test(.timeLimit(.minutes(2))) func issue1058OptionsDimensionsAndDefaultFormat() throws {
    let fixture = try ExportFixture(); defer { fixture.cleanup() }
    let engine = ExportEncoder()
    let inspection = try? engine.inspect(source: fixture.source, recipe: .identity)
    #expect(inspection != nil, "a valid source must be inspectable")
    guard let inspection else { return }
    #expect(inspection.defaultFormat == .jpeg)
    #expect(inspection.originalDimensions == ExportDimensions(width: 7, height: 5))
    let expected: [(ExportSize, ExportDimensions)] = [
        (.original, .init(width: 7, height: 5)), (.percent75, .init(width: 5, height: 4)),
        (.percent50, .init(width: 4, height: 3)), (.percent25, .init(width: 2, height: 1)),
    ]
    for (choice, dimensions) in expected {
        #expect(inspection.dimensions(for: choice) == dimensions)
        let options = try ExportOptions(format: .jpeg, size: choice)
        let encoded = try engine.encode(source: fixture.source, recipe: .identity, options: options)
        let decoded = try reopened(encoded).0
        #expect(encoded.dimensions == dimensions)
        #expect(decoded.width == dimensions.width && decoded.height == dimensions.height)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058SourceFormatFallbackAndNoScale() throws {
    let engine = ExportEncoder()
    for (type, expected) in [(UTType.png, ExportFormat.png), (.tiff, .jpeg)] {
        let fixture = try ExportFixture(type: type)
        defer { fixture.cleanup() }
        let inspection = try engine.inspect(source: fixture.source, recipe: .identity)
        #expect(inspection.defaultFormat == expected)
        let encoded = try engine.encode(source: fixture.source, recipe: .identity,
                                        options: ExportOptions(format: expected, size: .original))
        #expect(encoded.dimensions == .init(width: 7, height: 5))
        #expect(try reopened(encoded).0.width == 7 && reopened(encoded).0.height == 5)
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058SizeChoicesMonotoneAcrossOddAspectRatios() throws {
    let engine = ExportEncoder()
    for width in [1, 3, 5, 7, 11] { for height in [1, 2, 5, 9] {
        let fixture = try ExportFixture(width: width, height: height)
        defer { fixture.cleanup() }
        let inspection = try engine.inspect(source: fixture.source, recipe: .identity)
        var prior = inspection.originalDimensions
        for (size, scale) in [(ExportSize.percent75, 0.75), (.percent50, 0.5), (.percent25, 0.25)] {
            let next = inspection.dimensions(for: size)
            #expect(next.width >= 1 && next.height >= 1)
            #expect(next.width <= prior.width && next.height <= prior.height)
            #expect(abs(Double(next.width) - Double(width) * scale) <= 0.5 || next.width == 1)
            #expect(abs(Double(next.height) - Double(height) * scale) <= 0.5 || next.height == 1)
            prior = next
        }
    } }
}

@Test(.timeLimit(.minutes(2))) func issue1058OrientationThenRecipeThenResize() throws {
    let fixture = try ExportFixture(width: 63, height: 45, properties: [kCGImagePropertyOrientation: 6],
                                    embedThumbnail: true, pattern: true)
    defer { fixture.cleanup() }
    #expect(try jpegStarts(Data(contentsOf: fixture.source)) >= 2, "fixture carries an old embedded thumbnail")
    let engine = ExportEncoder()
    let originalSource = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let upright = try #require(CGImageSourceCreateThumbnailAtIndex(originalSource, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 63,
    ] as CFDictionary))
    #expect(upright.width == 45 && upright.height == 63)
    for orientation in Orientation.allCases {
        let recipe = EditRecipe(orientation: orientation)
        let inspection = try engine.inspect(source: fixture.source, recipe: recipe)
        let expected = orientation.orientedSize(width: 45, height: 63)
        #expect(inspection.originalDimensions == .init(width: expected.width, height: expected.height))
        let encoded = try engine.encode(source: fixture.source, recipe: recipe,
                                        options: ExportOptions(format: .jpeg, size: .original))
        let (decoded, properties, _) = try reopened(encoded)
        #expect(decoded.width == encoded.dimensions.width && decoded.height == encoded.dimensions.height)
        let reference = try EditRecipeRenderer.render(upright, recipe: recipe)
        for (x, y) in [(decoded.width / 4, decoded.height / 4), (decoded.width * 3 / 4, decoded.height / 4),
                       (decoded.width / 4, decoded.height * 3 / 4), (decoded.width * 3 / 4, decoded.height * 3 / 4)] {
            let got = try pixel(decoded, x: x, y: y)
            let want = try pixel(reference, x: x, y: y)
            #expect(zip(got.prefix(3), want.prefix(3)).allSatisfy { abs(Int($0.0) - Int($0.1)) < 35 },
                    "orientation \(orientation) must export the shared render pixels once")
        }
        #expect(properties[kCGImagePropertyOrientation] as? Int == 1)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == decoded.width)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == decoded.height)
        #expect(jpegStarts(encoded.data) == 1, "old embedded thumbnail must not survive")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058AlphaFormatAndWhiteJPEG() throws {
    let fixture = try ExportFixture(width: 80, height: 40, type: .png, alpha: true); defer { fixture.cleanup() }
    let engine = ExportEncoder()
    #expect(try engine.inspect(source: fixture.source, recipe: .identity).defaultFormat == .png)
    let png = try engine.encode(source: fixture.source, recipe: .identity, options: ExportOptions(format: .png))
    let jpeg = try engine.encode(source: fixture.source, recipe: .identity, options: ExportOptions(format: .jpeg))
    #expect(try reopened(png).2 == UTType.png.identifier)
    #expect(try reopened(jpeg).2 == UTType.jpeg.identifier)
    #expect(try reopened(png).0.alphaInfo != .none)
    let jpegImage = try reopened(jpeg).0
    let transparent = try pixel(jpegImage, x: 10, y: 20)
    #expect(transparent[0] > 235 && transparent[1] > 235 && transparent[2] > 235)
    let edge = try pixel(jpegImage, x: 45, y: 20)
    #expect(edge[0] > 220 && edge[1] > 90 && edge[1] < 180 && edge[2] > 90 && edge[2] < 180,
            "half-alpha red must be composited over white, without dark edges")
    let transparentPNG = try pixel(reopened(png).0, x: 10, y: 20)
    #expect(transparentPNG[3] == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1058MetadataPoliciesAndExactEstimate() throws {
    let fixture = try ExportFixture(properties: [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:09 12:00:00"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.25, kCGImagePropertyGPSLatitudeRef: "N"],
        kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["private"]],
    ], xmpGPS: true); defer { fixture.cleanup() }
    #expect(try Data(contentsOf: fixture.source).range(of: Data("GPSLatitude".utf8)) != nil,
            "fixture must carry XMP GPS")
    let engine = ExportEncoder()
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll, .removeAll] {
        let options = try ExportOptions(format: .jpeg, jpegQuality: 85, metadata: policy)
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)
        let estimate = try engine.estimateBytes(source: fixture.source, recipe: .identity, options: options)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path) == before)
        let encoded = try engine.encode(source: fixture.source, recipe: .identity, options: options)
        #expect(estimate == encoded.data.count && estimate > 0)
        let (_, properties, _) = try reopened(encoded)
        #expect((properties[kCGImagePropertyGPSDictionary] != nil) == (policy == .keepAll))
        #expect((properties[kCGImagePropertyExifDictionary] != nil) == (policy != .removeAll))
        #expect((properties[kCGImagePropertyIPTCDictionary] != nil) == (policy != .removeAll))
        let hasXMPGPS = encoded.data.range(of: Data("GPSLatitude".utf8)) != nil
        #expect(hasXMPGPS == (policy == .keepAll), "XMP GPS follows the selected metadata policy")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058QualityAndCorruptSource() throws {
    let fixture = try ExportFixture(width: 1, height: 3); defer { fixture.cleanup() }
    let engine = ExportEncoder()
    let inspection = try engine.inspect(source: fixture.source, recipe: .identity)
    #expect(inspection.dimensions(for: .percent25) == .init(width: 1, height: 1))
    for quality in [0, 85, 100] {
        let options = try ExportOptions(format: .jpeg, jpegQuality: quality)
        let encoded = try engine.encode(source: fixture.source, recipe: .identity, options: options)
        #expect(try reopened(encoded).2 == UTType.jpeg.identifier)
    }
    #expect(throws: ExportEngineError.invalidQuality) { try ExportOptions(format: .jpeg, jpegQuality: -1) }
    #expect(throws: ExportEngineError.invalidQuality) { try ExportOptions(format: .jpeg, jpegQuality: 101) }
    try Data("bad image".utf8).write(to: fixture.source)
    #expect(throws: ExportEngineError.unreadableSource) { try engine.inspect(source: fixture.source, recipe: .identity) }
}

@Test(.timeLimit(.minutes(2))) func issue1058ICCMatchesOutputPixelsForEveryPolicy() throws {
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let fixture = try ExportFixture(width: 40, height: 30, type: .png, pattern: true, colorSpace: p3)
    defer { fixture.cleanup() }
    let originalSource = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
    let originalImage = try #require(CGImageSourceCreateImageAtIndex(originalSource, 0, nil))
    let profile = try #require(originalImage.colorSpace?.copyICCData()) as Data
    let engine = ExportEncoder()
    for policy in [ExportMetadataPolicy.removeGPS, .keepAll, .removeAll] {
        let encoded = try engine.encode(source: fixture.source, recipe: .identity,
                                        options: ExportOptions(format: .png, metadata: policy))
        let output = try reopened(encoded).0
        #expect((try #require(output.colorSpace?.copyICCData()) as Data) == profile)
        for (x, y) in [(10, 8), (30, 8), (10, 23), (30, 23)] {
            let got = try pixel(output, x: x, y: y)
            let want = try pixel(originalImage, x: x, y: y)
            #expect(zip(got, want).allSatisfy { abs(Int($0.0) - Int($0.1)) < 5 })
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1058JPEGQualityChangesEncodedBytesAndEstimate() throws {
    let fixture = try ExportFixture(width: 80, height: 40, pattern: true)
    defer { fixture.cleanup() }
    let engine = ExportEncoder()
    let lowOptions = try ExportOptions(format: .jpeg, jpegQuality: 0)
    let highOptions = try ExportOptions(format: .jpeg, jpegQuality: 100)
    let low = try engine.encode(source: fixture.source, recipe: .identity, options: lowOptions)
    let high = try engine.encode(source: fixture.source, recipe: .identity, options: highOptions)
    #expect(low.data != high.data)
    #expect(low.data.count < high.data.count)
    #expect(try engine.estimateBytes(source: fixture.source, recipe: .identity, options: lowOptions) == low.data.count)
    #expect(try engine.estimateBytes(source: fixture.source, recipe: .identity, options: highOptions) == high.data.count)
}

@Test(.timeLimit(.minutes(2))) func issue1058DeviceRGBSourceExportsWithSRGBProfile() throws {
    let fixture = try ExportFixture(width: 20, height: 12, type: .png, colorSpace: CGColorSpaceCreateDeviceRGB())
    defer { fixture.cleanup() }
    let output = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
                                            options: ExportOptions(format: .png, metadata: .removeAll))
    let decoded = try reopened(output).0
    let embedded = try #require(decoded.colorSpace?.copyICCData()) as Data
    let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData()) as Data
    #expect(embedded == sRGB)
}

@Test(.timeLimit(.minutes(2))) func issue1058UnprofiledRenderedPixelsChooseSRGB() throws {
    let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    #expect(image.colorSpace?.copyICCData() == nil, "the fixture has no valid embedded profile")
    let chosen = ExportEncoder.outputSpace(for: image)
    let actual = try #require(chosen.copyICCData()) as Data
    let expected = try #require(CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData()) as Data
    #expect(actual == expected)
}

@Test(.timeLimit(.minutes(2))) func issue1058UnsupportedGrayPixelsChooseSRGB() throws {
    let gray = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
    let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8,
        bytesPerRow: 0, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let image = try #require(context.makeImage())
    #expect(image.colorSpace?.model == .monochrome)
    let chosen = ExportEncoder.outputSpace(for: image)
    let actual = try #require(chosen.copyICCData()) as Data
    let expected = try #require(CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData()) as Data
    #expect(actual == expected)
}

@Test(.timeLimit(.minutes(2))) func issue1058MalformedEmbeddedICCExportsAsSRGB() throws {
    let fixture = try ExportFixture(width: 32, height: 20)
    defer { fixture.cleanup() }
    let payload = Data("ICC_PROFILE\0".utf8) + Data([1, 1]) + Data(repeating: 0xA5, count: 128)
    let length = UInt16(payload.count + 2)
    var source = try Data(contentsOf: fixture.source)
    source.insert(contentsOf: Data([0xFF, 0xE2, UInt8(length >> 8), UInt8(length & 0xFF)]) + payload, at: 2)
    try source.write(to: fixture.source)
    #expect(source.range(of: Data("ICC_PROFILE".utf8)) != nil, "fixture carries a deliberately invalid ICC block")

    let encoded = try ExportEncoder().encode(source: fixture.source, recipe: .identity,
                                             options: ExportOptions(format: .png, metadata: .removeAll))
    let output = try reopened(encoded).0
    let profile = try #require(output.colorSpace?.copyICCData()) as Data
    let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData()) as Data
    #expect(profile == sRGB)
}
