import Foundation

public enum ExportFormat: Sendable, Equatable { case jpeg, png }
public enum ExportSize: CaseIterable, Sendable { case original, percent75, percent50, percent25 }
public enum ExportMetadataPolicy: Sendable, Equatable { case removeGPS, keepAll, removeAll }

public struct ExportOptions: Sendable {
    public let format: ExportFormat
    public let size: ExportSize
    public let jpegQuality: Int
    public let metadata: ExportMetadataPolicy

    public init(format: ExportFormat, size: ExportSize = .original, jpegQuality: Int = 85,
                metadata: ExportMetadataPolicy = .removeGPS) throws {
        throw ExportEngineError.encodeFailed
    }
}

public struct ExportDimensions: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int) { self.width = width; self.height = height }
}

public struct ExportInspection: Sendable {
    public let defaultFormat: ExportFormat
    public let originalDimensions: ExportDimensions
    public init(defaultFormat: ExportFormat, originalDimensions: ExportDimensions) {
        self.defaultFormat = defaultFormat
        self.originalDimensions = originalDimensions
    }
    public func dimensions(for size: ExportSize) -> ExportDimensions { fatalError("P5-04-WI-1 stub") }
}
