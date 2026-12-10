import AppKit
import MadoInfrastructure
import UniformTypeIdentifiers

enum ExportSavePanelBindingError: Error, Equatable {
    case selectionUnavailable
    case targetChanged
    case sourceIsTarget
    case targetIsFolder
    case lookupFailed(Int32)
}

struct ExportSaveSelection: Equatable {
    let url: URL
    let intent: ExportWriteIntent
}

/// A testable record of one native Save submission and its eventual URL validation.
@MainActor final class ExportSavePanelBinding {
    init(source: URL) {}
    func filename(_ name: String, confirmed: Bool, displayedURL: URL?) {}
    func validate(_ url: URL) throws {}
    func complete(response: NSApplication.ModalResponse, selectedURL: URL?) throws -> ExportSaveSelection? {
        nil
    }
}

/// Native presentation stays separate from the options panel and export command.
@MainActor final class ExportSavePanel: NSObject, NSOpenSavePanelDelegate {
    func choose(source: URL, directory: URL, proposedName: String, type: UTType,
                window: NSWindow?) async throws -> ExportSaveSelection? {
        nil
    }
}
