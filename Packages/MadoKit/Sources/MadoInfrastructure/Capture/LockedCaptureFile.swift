import Darwin
import Foundation

/// A private payload file with an independent flock claim. The payload is replaced while the claim is held.
struct LockedCaptureFile {
    static func sweepTemporaryFiles(in directory: URL, now: Date, olderThan: TimeInterval = 60) {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for url in urls {
            guard url.lastPathComponent.hasPrefix(".capture-") else { continue }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            let age = now.timeIntervalSince(modified)
            if age > olderThan { _ = unlink(url.path) }
        }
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
