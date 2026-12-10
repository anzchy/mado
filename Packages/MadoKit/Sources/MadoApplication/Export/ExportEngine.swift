import Foundation
import MadoCore

public enum ExportEngineError: Error, Equatable, Sendable {
    case unreadableSource, invalidQuality, renderFailed, encodeFailed
}

public struct EncodedExport: Sendable {
    public let data: Data
    public let format: ExportFormat
    public let dimensions: ExportDimensions
    public init(data: Data, format: ExportFormat, dimensions: ExportDimensions) {
        self.data = data
        self.format = format
        self.dimensions = dimensions
    }
}

/// Encodes only. The #1059 writer owns destination identity, access and file commit.
public protocol ExportEngine: Sendable {
    func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection
    func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport
    func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int
}
