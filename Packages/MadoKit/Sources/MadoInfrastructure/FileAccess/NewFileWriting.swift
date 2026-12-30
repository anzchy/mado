import Foundation
import MadoApplication

/// Creates a new file whole or not at all (#1290 fix1). The bytes go to a hidden file next to it, which then takes the
/// final name in one rename that never replaces a file, so a write cut off (a full disk, or the Capture Bar helper ending
/// at its quit bound) never leaves a half-written file under the final name. A process that ends mid-write can leave
/// only the hidden file.
///
/// Only a volume without that rename (ENOTSUP; renamex_np(2)) takes another way (#1290 fix2): a hard link gives the
/// whole hidden file its final name in one step that never replaces a file, and the hidden name goes. A volume without
/// hard links too (link(2) ENOTSUP, a FAT volume) gets the bytes written straight to the final name, as every save was
/// before #1290; a write that fails there removes its own partial file. Remaining limit on such a volume: a process
/// killed in mid-write leaves its partial file under the final name. Every other rename or link failure removes the
/// hidden file and is thrown, as any failed save.
///
/// The hidden file is this writer's own and never had the final name; discarding it deletes nothing the user saved. The
/// straight write creates the final name exclusively (an existing file throws `alreadyExists` and is left alone), so a
/// file there after any other failure is that write's own partial file.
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

    static let systemLink: @Sendable (URL, URL) throws -> Void = { from, to in
        guard Darwin.link(from.path, to.path) != 0 else { return }
        let code = errno
        if code == EEXIST { throw CaptureFileError.alreadyExists }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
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
            return
        } catch let error where Self.isUnsupported(error) {
            // No exclusive rename on this volume: a hard link instead, below.
        } catch {
            discard(hidden)
            throw error
        }
        do {
            try link(hidden, url)
            discard(hidden)
            return
        } catch let error where Self.isUnsupported(error) {
            discard(hidden)
        } catch {
            discard(hidden)
            throw error
        }
        // Neither: straight to the final name, created exclusively.
        do {
            try write(data, url)
        } catch CaptureFileError.alreadyExists {
            throw CaptureFileError.alreadyExists
        } catch {
            discard(url)
            throw error
        }
    }

    /// The volume has no such call (ENOTSUP): the only failure that takes the next way to the final name.
    private static func isUnsupported(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOTSUP)
    }

    private func discard(_ own: URL) { try? FileManager.default.removeItem(at: own) }
}
