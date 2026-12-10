import AppKit
import MadoApplication
import MadoInfrastructure

/// The later native command and departure prompt consume this observable result.
enum SaveEditedCopyResult: Equatable {
    case saved(URL)
    case cancelled
    case failed(SaveEditedCopyFailure)
}

enum SaveEditedCopyFailure: Error, Equatable {
    case sourceUnavailable
    case encode
    case write(ExportWriteError)
}

extension CanvasWindowController {
    func saveEditedCopy() async throws -> SaveEditedCopyResult { throw SaveEditedCopyFailure.sourceUnavailable }
}
