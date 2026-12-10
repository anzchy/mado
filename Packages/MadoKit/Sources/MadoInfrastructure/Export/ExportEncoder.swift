import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import MadoApplication
import MadoCore

/// Encodes a payload; #1059 owns destination choice, authorization and file commit.
public struct ExportEncoder: ExportEngine {
    public init() {}

    public func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        let input = try prepared(source: source, recipe: recipe)
        let format: ExportFormat = try Self.hasTransparency(input.image) ? .png
            : (input.type == UTType.png.identifier ? .png : .jpeg)
        return ExportInspection(defaultFormat: format,
                                originalDimensions: .init(width: input.image.width, height: input.image.height))
    }

    public func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        let input = try prepared(source: source, recipe: recipe)
        let size = ExportInspection(defaultFormat: .jpeg,
                                    originalDimensions: .init(width: input.image.width, height: input.image.height))
            .dimensions(for: options.size)
        let space = Self.outputSpace(for: input.image)
        let pixels = try Self.draw(input.image, size: size, format: options.format, space: space)
        let bytes = NSMutableData()
        let type = options.format == .png ? UTType.png.identifier : UTType.jpeg.identifier
        // JPEG and PNG are platform encoders present on every supported macOS release.
        let destination = CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil)!
        let properties = Self.properties(input.properties, size: size, options: options)
        let metadata = Self.metadata(input.source, policy: options.metadata)
        let xmp = metadata.flatMap { CGImageMetadataCreateXMPData($0, nil) as Data? }
        let needsExtendedXMP = options.format == .jpeg && xmp.map { Self.standardXMPPrefix.count + $0.count > 65533 } == true
        if let metadata, options.format == .png {
            CGImageDestinationAddImageAndMetadata(destination, pixels, metadata, properties as CFDictionary)
        } else { CGImageDestinationAddImage(destination, pixels, properties as CFDictionary) }
        guard CGImageDestinationFinalize(destination), bytes.length > 0 else { throw ExportEngineError.encodeFailed }
        var data = bytes as Data
        if options.format == .jpeg {
            if options.metadata == .removeAll { data = Self.removingExif(from: data) }
            else if let xmp {
                data = try needsExtendedXMP ? Self.insertingExtendedXMP(xmp, into: data)
                    : Self.insertingXMP(xmp, into: data)
            }
        }
        return EncodedExport(data: data, format: options.format, dimensions: size)
    }

    public func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int {
        try encode(source: source, recipe: recipe, options: options).data.count
    }

    private struct Input {
        let source: CGImageSource
        let image: CGImage
        let type: String?
        let properties: [CFString: Any]
    }

    private func prepared(source url: URL, recipe: EditRecipe) throws -> Input {
        guard url.isFileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
              ] as CFDictionary) else { throw ExportEngineError.unreadableSource }
        let image: CGImage
        do { image = try EditRecipeRenderer.render(upright, recipe: recipe) }
        catch { throw ExportEngineError.renderFailed }
        return Input(source: source, image: image, type: CGImageSourceGetType(source) as String?, properties: properties)
    }

    static func outputSpace(for image: CGImage) -> CGColorSpace {
        if let source = image.colorSpace, source.model == .rgb,
           let icc = source.copyICCData(), CGColorSpace(iccData: icc) != nil { return source }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    private static func draw(_ image: CGImage, size: ExportDimensions, format: ExportFormat,
                             space: CGColorSpace) throws -> CGImage {
        let alpha: CGImageAlphaInfo = format == .jpeg ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: size.width, height: size.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: alpha.rawValue) else { throw ExportEngineError.encodeFailed }
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if format == .jpeg {
            context.setFillColor(CGColor(colorSpace: space, components: [1, 1, 1, 1])!)
            context.fill(bounds)
        }
        context.interpolationQuality = size.width == image.width && size.height == image.height ? .none : .high
        context.draw(image, in: bounds)
        guard let result = context.makeImage() else { throw ExportEngineError.encodeFailed }
        return result
    }

    private static func hasTransparency(_ image: CGImage) throws -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw ExportEngineError.encodeFailed }
        return stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] != 255 }
    }

    private static func properties(_ source: [CFString: Any], size: ExportDimensions,
                                   options: ExportOptions) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        if options.metadata != .removeAll {
            result = filtered(source, removeGPS: options.metadata == .removeGPS)
            if var exif = result[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = size.width
                exif[kCGImagePropertyExifPixelYDimension] = size.height
                result[kCGImagePropertyExifDictionary] = exif
            }
        }
        result[kCGImagePropertyOrientation] = 1
        result[kCGImagePropertyPixelWidth] = size.width
        result[kCGImagePropertyPixelHeight] = size.height
        if options.format == .jpeg {
            result[kCGImageDestinationLossyCompressionQuality] = Double(options.jpegQuality) / 100
        }
        return result
    }

    private static func filtered(_ source: [CFString: Any], removeGPS: Bool) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        for (key, value) in source {
            let name = (key as String).lowercased()
            if name.contains("thumbnail") || name.contains("preview") || [
                "orientation", "pixelwidth", "pixelheight", "pixelxdimension", "pixelydimension",
                "imagewidth", "imageheight", "imagelength",
            ].contains(name) { continue }
            if removeGPS && name.contains("gps") { continue }
            if let nested = value as? [CFString: Any] {
                let copy = filtered(nested, removeGPS: removeGPS)
                if !copy.isEmpty { result[key] = copy }
            } else { result[key] = value }
        }
        return result
    }

    private static func metadata(_ source: CGImageSource, policy: ExportMetadataPolicy) -> CGImageMetadata? {
        guard policy != .removeAll, let original = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
              let copy = CGImageMetadataCreateMutableCopy(original) else { return nil }
        var paths: [CFString] = []
        CGImageMetadataEnumerateTagsUsingBlock(copy, nil,
            [kCGImageMetadataEnumerateRecursively: true] as CFDictionary) { path, _ in
            let name = (path as String).lowercased()
            let isTechnical = name.split(separator: ":").last.map {
                ["orientation", "imagewidth", "imageheight", "imagelength", "pixelwidth", "pixelheight",
                 "pixelxdimension", "pixelydimension"].contains(String($0))
            } == true
            if (policy == .removeGPS && name.contains("gps"))
                || name.contains("thumbnail") || name.contains("preview")
                || isTechnical {
                paths.append(path)
            }
            return true
        }
        for path in paths { _ = CGImageMetadataRemoveTagWithPath(copy, nil, path) }
        return copy
    }

    private static let standardXMPPrefix = Data("http://ns.adobe.com/xap/1.0/\0".utf8)

    /// JPEG metadata is inserted once after ImageIO writes pixels and EXIF properties.
    /// ImageIO can drop large XMP when the source has baked orientation, so extended packets are explicit.
    private static func insertingXMP(_ xmp: Data, into jpeg: Data) throws -> Data {
        let payload = standardXMPPrefix + xmp
        guard jpeg.count >= 2, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { throw ExportEngineError.encodeFailed }
        return Data([0xFF, 0xD8]) + (try xmpSegment(payload)) + jpeg.dropFirst(2)
    }

    private static func insertingExtendedXMP(_ xmp: Data, into jpeg: Data) throws -> Data {
        guard jpeg.count >= 2, jpeg[0] == 0xFF, jpeg[1] == 0xD8,
              xmp.count <= Int(UInt32.max) else { throw ExportEngineError.encodeFailed }
        let digest = Insecure.MD5.hash(data: xmp).map { String(format: "%02X", $0) }.joined()
        let main = Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmpNote="http://ns.adobe.com/xmp/note/" xmpNote:HasExtendedXMP="\(digest)"/></rdf:RDF></x:xmpmeta>
            """.utf8)
        var result = Data([0xFF, 0xD8])
        result.append(try xmpSegment(standardXMPPrefix + main))
        let prefix = Data("http://ns.adobe.com/xmp/extension/\0".utf8) + Data(digest.utf8)
        let chunkSize = 65533 - prefix.count - 8
        for offset in stride(from: 0, to: xmp.count, by: chunkSize) {
            var payload = prefix
            for value in [UInt32(xmp.count), UInt32(offset)] {
                payload.append(UInt8((value >> 24) & 0xFF))
                payload.append(UInt8((value >> 16) & 0xFF))
                payload.append(UInt8((value >> 8) & 0xFF))
                payload.append(UInt8(value & 0xFF))
            }
            payload.append(xmp[offset..<min(offset + chunkSize, xmp.count)])
            result.append(try xmpSegment(payload))
        }
        result.append(jpeg.dropFirst(2))
        return result
    }

    private static func xmpSegment(_ payload: Data) throws -> Data {
        guard payload.count <= 65533 else { throw ExportEngineError.encodeFailed }
        let length = UInt16(payload.count + 2)
        return Data([0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)]) + payload
    }

    /// ImageIO synthesizes a minimal EXIF APP1 even for pixels-only JPEGs. Remove that block for remove-all.
    private static func removingExif(from jpeg: Data) -> Data {
        let bytes = [UInt8](jpeg)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return jpeg }
        var result = Data(bytes[0..<2])
        var offset = 2
        while offset + 4 <= bytes.count, bytes[offset] == 0xFF {
            let marker = bytes[offset + 1]
            if marker == 0xDA { break }
            let length = Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            guard length >= 2, offset + length + 2 <= bytes.count else { return jpeg }
            let start = offset + 4
            let isExif = marker == 0xE1 && start + 6 <= bytes.count
                && bytes[start..<(start + 6)].elementsEqual([69, 120, 105, 102, 0, 0])
            if !isExif { result.append(contentsOf: bytes[offset..<(offset + length + 2)]) }
            offset += length + 2
        }
        result.append(contentsOf: bytes[offset...])
        return result
    }
}
