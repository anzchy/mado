import Foundation
import MadoApplication

/// Creates a new file whole or not at all (#1290 fix1). The bytes go to a hidden file next to it, which then takes the
/// final name in one rename that never replaces a file, so a write cut off (a full disk, or the Capture Bar helper ending
/// at its quit bound) never leaves a half-written file under the final name. A process that ends mid-write can leave
/// only the hidden file. On a volume without that rename the file is written straight to its final name.
///
/// The hidden file is this writer's own and never had the final name; discarding it deletes nothing the user saved.
struct NewFileWriting: Sendable {
    /// Creates `url` with `data`; an existing file throws `CaptureFileError.alreadyExists`.
    var write: @Sendable (Data, URL) throws -> Void
    /// Gives `from` the name `to` in one step, never replacing a file: an existing `to` throws
    /// `CaptureFileError.alreadyExists`; a volume without that kind of rename throws something else.
    var move: @Sendable (URL, URL) throws -> Void
    /// Gives the file at `from` the further name `to` in one step, never replacing a file (#1290 fix2): an existing `to`
    /// throws `CaptureFileError.alreadyExists`; a volume without hard links throws something else.
    var link: @Sendable (URL, URL) throws -> Void = Self.systemLink

    static let system = NewFileWriting(write: { data, url in
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw CaptureFileError.alreadyExists
        }
    }, move: { from, to in
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        if code == EEXIST { throw CaptureFileError.alreadyExists }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    })

    static let systemLink: @Sendable (URL, URL) throws -> Void = { _, _ in
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTSUP))
    }

    /// Creates `url` with `data`, or throws and leaves no file of its own behind.
    func create(_ data: Data, at url: URL) throws {
        let hidden = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part", isDirectory: false)
        do {
            try write(data, hidden)
        } catch {
            discard(hidden)
            throw error
        }
        do {
            try move(hidden, url)
        } catch CaptureFileError.alreadyExists {
            discard(hidden)
            throw CaptureFileError.alreadyExists
        } catch {
            // No exclusive rename here: straight to the final name.
            discard(hidden)
            try write(data, url)
        }
    }

    private func discard(_ hidden: URL) { try? FileManager.default.removeItem(at: hidden) }
}
