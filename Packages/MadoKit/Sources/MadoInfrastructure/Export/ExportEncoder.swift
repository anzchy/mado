import Foundation
import MadoApplication
import MadoCore

public struct ExportEncoder: ExportEngine {
    public init() {}
    public func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        throw ExportEngineError.encodeFailed
    }
    public func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        throw ExportEngineError.encodeFailed
    }
    public func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int {
        throw ExportEngineError.encodeFailed
    }
}
