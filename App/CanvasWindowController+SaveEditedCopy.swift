import AppKit
import ImageIO
import UniformTypeIdentifiers
import MadoApplication
import MadoCore
import MadoInfrastructure

enum SaveEditedCopyResult: Equatable {
    case saved(URL), cancelled, failed(SaveEditedCopyFailure)
}

enum SaveEditedCopyFailure: Error, Equatable {
    case sourceUnavailable, encode, write(ExportWriteError)
}

/// Refuse the original at panel validation time, before AppKit offers replacement.
@MainActor private final class EditedCopyPanelValidator: NSObject, NSOpenSavePanelDelegate {
    let source: URL
    init(source: URL) { self.source = source }
    func panel(_ sender: Any, validate url: URL) throws {
        do { try ExportWriter.checkTarget(url, source: source) }
        catch { throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                              userInfo: [NSLocalizedDescriptionKey: String(localized: "The file couldn't be written.")]) }
    }
}

extension CanvasWindowController {
    /// Eligibility for the Viewer command. Departure saves use the lower-level operation directly.
    var canSaveEditedCopyFromMenu: Bool {
        editedCopyTask == nil && editedCopyInFlight == nil && editedCopyCommandContextAvailable()
    }

    /// #1236: a departure's 保存副本 runs inside Annotate Mode (`forDeparture`), so a failed or cancelled save keeps
    /// the mode; the menu's Save Copy stays off there.
    private func editedCopyCommandContextAvailable(forDeparture: Bool = false) -> Bool {
        session.mode == .viewing && !gridShellVisible && (forDeparture || !session.isAnnotating)
            && session.imageStatus == .showing && session.imageLoader.presented != nil
            && session.imageLoader.fileURL != nil && canvas.hasImage
            && EditRecipe.isEditable(formatIdentifier: canvas.formatIdentifier)
            && window?.attachedSheet == nil
    }
    /// A fixed-options copy of one captured Viewer image. No selection or edit checkpoint changes here.
    func saveEditedCopy(forDeparture: Bool = false) async throws -> SaveEditedCopyResult {
        guard editedCopyInFlight == nil else { return .cancelled }
        guard forDeparture || !session.isAnnotating, let source = session.imageLoader.fileURL,
              session.imageLoader.presented != nil,
              EditRecipe.isEditable(formatIdentifier: canvas.formatIdentifier) else { return .failed(.sourceUnavailable) }
        let generation = session.imageLoader.generation
        let operation = UUID()
        editedCopyInFlight = operation
        defer { if editedCopyInFlight == operation { editedCopyInFlight = nil } }
        let recipe = session.editRecipe, engine = editedCopyEngine, hook = editedCopyWriterHook
        let services: AccessServices
        do { services = try await accessServices.value }
        catch { return .failed(.write(.accessLost)) }
        let encoded: EncodedExport
        do {
            let root = await services.files.rootCovering(source)
            let access: AccessRequest = root.map { .root($0, file: source) } ?? .fileGrant(source)
            encoded = try await services.files.withLease(access) { lease in
                let readURL = lease.rootID == nil ? lease.url : source
                return try await Task.detached(priority: .userInitiated) {
                    guard let image = CGImageSourceCreateWithURL(readURL as CFURL, nil),
                          let type = CGImageSourceGetType(image) as String? else { throw ExportEngineError.unreadableSource }
                    let inspection = try engine.inspect(source: readURL, recipe: recipe)
                    // Opaque JPEG stays JPEG. Opaque PNG, transparent results and all other editable inputs use PNG.
                    let format: ExportFormat = type == UTType.jpeg.identifier && inspection.defaultFormat == .jpeg
                        ? .jpeg : .png
                    let options = try ExportOptions(format: format, size: .original, jpegQuality: 85, metadata: .removeGPS)
                    return try engine.encode(source: readURL, recipe: recipe, options: options)
                }.value
            }
        } catch is CancellationError { return .cancelled }
        catch { return .failed(.encode) }

        let folder = source.deletingLastPathComponent()
        let suffix = encoded.format == .jpeg ? "jpg" : "png"
        let stem = source.deletingPathExtension().lastPathComponent + "-edited"
        let remembered = editedCopySequence
        var number = remembered?.source == source && remembered?.generation == generation
            ? remembered?.nextNumber ?? 1 : 1
        func name() -> String { stem + (number > 1 ? "-\(number)" : "") + "." + suffix }
        func destination() -> URL { folder.appendingPathComponent(name()) }
        func saved(_ url: URL) -> SaveEditedCopyResult {
            if session.imageLoader.fileURL == source && session.imageLoader.generation == generation {
                editedCopySequence = (source, generation, number + 1)
            }
            return .saved(url)
        }
        let writer = ExportWriter(leases: services.files, stepHook: hook)
        func writeInRoot(_ root: AccessRootID) async throws -> URL {
            // An exclusive create can lose a race to another writer; advance without touching that file.
            for _ in 0..<1_000 {
                let target = destination()
                do { return try await writer.write(encoded.data, to: target, source: source,
                                                   intent: .create, access: .root(root, file: target)) }
                catch ExportWriteError.targetExists { number += 1 }
            }
            throw ExportWriteError.targetExists
        }
        if let root = await services.files.rootCovering(source) {
            do { return saved(try await writeInRoot(root)) }
            catch ExportWriteError.permissionDenied {
                // A pre-read-write bookmark gets the same one-time re-grant path as Annotated Copy.
                if let rootFolder = await services.files.rootURL(root),
                   let chosen = await annotateUI.regrantFolder(rootFolder, purpose: .editedCopy, window: window),
                   let rebound = try? await services.reselect(root, folder: chosen, reference: nil), rebound.restored,
                   let currentRoot = await services.files.rootCovering(source) {
                    do { return saved(try await writeInRoot(currentRoot)) }
                    catch ExportWriteError.permissionDenied { /* Continue to the system panel. */ }
                    catch let error as ExportWriteError { return .failed(.write(error)) }
                    catch { return .failed(.write(.writeFailed)) }
                }
            } catch let error as ExportWriteError { return .failed(.write(error)) }
            catch { return .failed(.write(.writeFailed)) }
        }
        let type: UTType = encoded.format == .jpeg ? .jpeg : .png
        let selected: URL?
        if let editedCopyPanel { selected = await editedCopyPanel(folder, name(), type, window) }
        else { selected = await chooseEditedCopyLocation(folder: folder, name: name(), type: type, source: source) }
        guard let selected else { return .cancelled }
        do { return saved(try await writer.write(encoded.data, to: selected, source: source,
                                                 intent: .create, access: nil)) }
        catch let error as ExportWriteError { return error == .cancelled ? .cancelled : .failed(.write(error)) }
        catch { return .failed(.write(.writeFailed)) }
    }

    private func chooseEditedCopyLocation(folder: URL, name: String, type: UTType, source: URL) async -> URL? {
        let panel = NSSavePanel(), validator = EditedCopyPanelValidator(source: source)
        panel.delegate = validator
        panel.directoryURL = folder
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let response: NSApplication.ModalResponse
        if let window, window.isVisible {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
        } else { response = panel.runModal() }
        return response == .OK ? panel.url : nil
    }

    /// The later native action calls this once; stale completions never present feedback.
    func requestSaveEditedCopy(forDeparture: Bool = false) {
        guard editedCopyTask == nil, editedCopyInFlight == nil,
              editedCopyCommandContextAvailable(forDeparture: forDeparture) else { return }
        let source = session.imageLoader.fileURL, generation = session.imageLoader.generation, recipe = session.editRecipe
        editedCopyTask = Task { [weak self] in
            guard let self else { return .cancelled }
            // The command may have waited on the main actor while a newer image or edit took over.
            guard self.session.imageLoader.fileURL == source,
                  self.session.imageLoader.generation == generation,
                  self.session.editRecipe == recipe,
                  self.editedCopyCommandContextAvailable(forDeparture: forDeparture) else {
                self.editedCopyTask = nil
                return .cancelled
            }
            let result = (try? await self.saveEditedCopy(forDeparture: forDeparture)) ?? .failed(.encode)
            self.editedCopyTask = nil
            guard self.session.imageLoader.fileURL == source,
                  self.session.imageLoader.generation == generation,
                  self.session.editRecipe == recipe, self.window?.isVisible == true else { return result }
            // #1236 fix1 M1: a departure's copy was written, so its Annotate Mode ends before the feedback, as when the
            // mode was left before the copy started: the viewer's 「已存储为」 bar shows and is announced. A failed or
            // cancelled copy keeps the mode.
            if forDeparture, case .saved = result, self.session.isAnnotating,
               self.session.annotateMode?.needsPrompt != true {
                self.leaveAnnotateMode(.escape, proceed: {})
            }
            if let editedCopyFeedback { editedCopyFeedback(result) }
            else {
                switch result {
                case .saved(let url): annotateUI.showSaved(url, window: window)
                case .failed:
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = String(localized: "The file couldn't be written.")
                    alert.beginSheetModal(for: window!) { _ in }
                case .cancelled: break
                }
            }
            return result
        }
    }
}
