import AppKit
import Darwin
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
    private struct Candidate: Equatable {
        let url: URL
        let intent: ExportWriteIntent
    }

    private let source: URL
    private var candidate: Candidate?
    private var validated: Candidate?
    private var captureError: ExportSavePanelBindingError?

    init(source: URL) { self.source = source }

    /// `displayedURL` is the panel's already-normalized URL at the confirmed Save click.
    /// The native Replace prompt follows this callback on the supported host.
    func filename(_ name: String, confirmed: Bool, displayedURL: URL?) {
        candidate = nil
        validated = nil
        captureError = nil
        guard confirmed else { return }
        guard let displayedURL else { captureError = .selectionUnavailable; return }
        do {
            candidate = Candidate(url: displayedURL.standardizedFileURL,
                                  intent: try Self.intent(at: displayedURL))
        } catch let error as ExportSavePanelBindingError {
            captureError = error
        } catch {
            captureError = .selectionUnavailable
        }
    }

    func validate(_ url: URL) throws {
        validated = nil
        if let captureError { throw captureError }
        guard let candidate else { throw ExportSavePanelBindingError.selectionUnavailable }
        guard url.standardizedFileURL == candidate.url else { throw ExportSavePanelBindingError.targetChanged }
        do {
            try ExportWriter.checkTarget(url, source: source)
        } catch let error as ExportWriteError {
            throw Self.bindingError(error)
        }
        guard try Self.intent(at: url) == candidate.intent else {
            throw ExportSavePanelBindingError.targetChanged
        }
        validated = candidate
    }

    func complete(response: NSApplication.ModalResponse, selectedURL: URL?) throws -> ExportSaveSelection? {
        defer { candidate = nil; validated = nil; captureError = nil }
        guard response == .OK else { return nil }
        guard let candidate, validated == candidate, let selectedURL else {
            throw ExportSavePanelBindingError.selectionUnavailable
        }
        guard selectedURL.standardizedFileURL == candidate.url else {
            throw ExportSavePanelBindingError.targetChanged
        }
        do {
            try ExportWriter.checkTarget(selectedURL, source: source)
        } catch let error as ExportWriteError {
            throw Self.bindingError(error)
        }
        guard try Self.intent(at: selectedURL) == candidate.intent else {
            throw ExportSavePanelBindingError.targetChanged
        }
        return ExportSaveSelection(url: selectedURL, intent: candidate.intent)
    }

    private static func intent(at url: URL) throws -> ExportWriteIntent {
        var entry = stat()
        if lstat(url.path, &entry) != 0 {
            let code = errno
            if code == ENOENT {
                var parent = stat()
                if stat(url.deletingLastPathComponent().path, &parent) != 0 {
                    throw ExportSavePanelBindingError.lookupFailed(errno)
                }
                guard parent.st_mode & S_IFMT == S_IFDIR else {
                    throw ExportSavePanelBindingError.lookupFailed(ENOTDIR)
                }
                return .create
            }
            throw ExportSavePanelBindingError.lookupFailed(code)
        }
        if entry.st_mode & S_IFMT == S_IFDIR { throw ExportSavePanelBindingError.targetIsFolder }
        do {
            let first = try ExportWriteIntent.replacing(url)
            // The two observations must agree even if a fixture changes during this callback.
            guard try first == ExportWriteIntent.replacing(url) else {
                throw ExportSavePanelBindingError.targetChanged
            }
            return first
        } catch let error as ExportWriteError {
            throw bindingError(error)
        }
    }

    private static func bindingError(_ error: ExportWriteError) -> ExportSavePanelBindingError {
        switch error {
        case .sourceIsTarget: .sourceIsTarget
        case .targetIsFolder: .targetIsFolder
        case .targetChanged, .targetExists: .targetChanged
        default: .selectionUnavailable
        }
    }
}

/// Native presentation stays separate from the options panel and export command.
@MainActor final class ExportSavePanel: NSObject, NSOpenSavePanelDelegate {
    private var binding: ExportSavePanelBinding?

    func choose(source: URL, directory: URL, proposedName: String, type: UTType,
                window: NSWindow?) async throws -> ExportSaveSelection? {
        let panel = NSSavePanel()
        let binding = ExportSavePanelBinding(source: source)
        self.binding = binding
        defer { self.binding = nil; panel.delegate = nil }
        panel.delegate = self
        panel.directoryURL = directory
        panel.nameFieldStringValue = proposedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else {
            response = panel.runModal()
        }
        return try binding.complete(response: response, selectedURL: panel.url)
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        binding?.filename(filename, confirmed: okFlag, displayedURL: (sender as? NSSavePanel)?.url)
        return filename
    }

    func panel(_ sender: Any, validate url: URL) throws {
        do {
            guard let binding else { throw ExportSavePanelBindingError.selectionUnavailable }
            try binding.validate(url)
        } catch {
            let message: String
            if let error = error as? ExportSavePanelBindingError, error == .sourceIsTarget {
                message = String(localized: "The exported copy can’t replace the original image.")
            } else {
                message = String(localized: "The destination file changed. Choose it again.")
            }
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                          userInfo: [NSURLErrorKey: url, NSLocalizedDescriptionKey: message])
        }
    }
}
