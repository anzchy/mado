import Darwin
import Foundation

/// A private payload file with an independent flock claim. The payload is replaced while the claim is held.
struct LockedCaptureFile {
    static func sweepTemporaryFiles(in directory: URL, now: Date, olderThan: TimeInterval = 60) {
        fatalError("stub")
    }
    let payloadURL: URL
    let lockURL: URL
    let writer: (Int32, UnsafeRawPointer, Int) -> Int

    init(payloadURL: URL, lockURL: URL,
         writer: @escaping (Int32, UnsafeRawPointer, Int) -> Int = Darwin.write) {
        self.payloadURL = payloadURL; self.lockURL = lockURL; self.writer = writer
    }

    func claim<T>(_ body: () -> T?) -> T? {
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 { guard errno == EINTR else { return nil } }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    func read() -> Data? { try? Data(contentsOf: payloadURL) }

    @discardableResult func replace(_ data: Data) -> Bool {
        let temporary = payloadURL.deletingLastPathComponent().appendingPathComponent(".capture-\(UUID().uuidString)")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var success = true
        let bytes = (data as NSData).bytes
        var offset = 0
        while offset < data.count {
            let written = writer(fd, bytes.advanced(by: offset), data.count - offset)
            if written > 0 { offset += written }
            else if written < 0 && errno == EINTR { continue }
            else { success = false; break }
        }
        if close(fd) != 0 { success = false }
        if success { success = rename(temporary.path, payloadURL.path) == 0 }
        if !success { unlink(temporary.path) }
        return success
    }

    @discardableResult func empty() -> Bool { replace(Data()) }
}
