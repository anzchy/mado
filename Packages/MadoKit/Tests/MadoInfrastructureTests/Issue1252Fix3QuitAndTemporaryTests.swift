import Darwin
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

@Test(.timeLimit(.minutes(2))) func issue1252Fix3QuitBoundedByHeldFileLock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("quit-lock-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let lockURL = directory.appendingPathComponent(FileCaptureTextHandoff.requestLockFileName)
    let fd = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
    #expect(fd >= 0)
    guard fd >= 0 else { return }
    #expect(flock(fd, LOCK_EX) == 0)
    let queue = CaptureTextWithdrawalQueue()
    let store = FileCaptureTextHandoff(directory: directory)
    let completed = ManagedAtomicQuitFlag()
    queue.enqueue {
        store.withdraw(UUID(), now: Date())
        completed.set()
    }
    await CaptureTextQuitDrain.wait(atMost: 0.05, queue: queue)
    #expect(!completed.read())
    flock(fd, LOCK_UN)
    close(fd)
    await queue.drain()
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3QuitWaitsForWriteWithoutHeldLock() async {
    let queue = CaptureTextWithdrawalQueue()
    let release = QuitSignal()
    let completed = ManagedAtomicQuitFlag()
    let write = Task.detached { () -> Bool in
        await release.wait()
        completed.set()
        return true
    }
    queue.trackWrite(write)
    Task.detached {
        try? await Task.sleep(for: .milliseconds(100))
        await release.signal()
    }
    await CaptureTextQuitDrain.wait(atMost: 60, queue: queue)
    #expect(completed.read())
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3QuitWaitsForWithdrawalWithoutHeldLock() async {
    let queue = CaptureTextWithdrawalQueue()
    let release = DispatchSemaphore(value: 0)
    let completed = ManagedAtomicQuitFlag()
    queue.enqueue {
        release.wait()
        completed.set()
    }
    Task.detached {
        try? await Task.sleep(for: .milliseconds(100))
        release.signal()
    }
    await CaptureTextQuitDrain.wait(atMost: 60, queue: queue)
    #expect(completed.read())
}

private final class ManagedAtomicQuitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    func read() -> Bool { lock.withLock { value } }
}

private actor QuitSignal {
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func signal() {
        opened = true
        waiter?.resume()
        waiter = nil
    }
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3SweepsOnlyOldRegularCaptureTemporaries() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-temp-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let old = directory.appendingPathComponent(".capture-old")
    let fresh = directory.appendingPathComponent(".capture-fresh")
    let other = directory.appendingPathComponent("keep-old")
    let target = directory.appendingPathComponent("target")
    let link = directory.appendingPathComponent(".capture-link")
    for url in [old, fresh, other, target] { try Data([1]).write(to: url) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let now = Date()
    for url in [old, other, target] {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-61)], ofItemAtPath: url.path)
    }
    let store = FileCaptureTextHandoff(directory: directory)
    store.sweep(now: now)
    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: fresh.path))
    #expect(FileManager.default.fileExists(atPath: other.path))
    #expect(FileManager.default.fileExists(atPath: target.path))
    #expect(FileManager.default.fileExists(atPath: link.path))
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3HelperLaunchSweepsOnlyOldTemporaries() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("capture-launch-temp-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let old = directory.appendingPathComponent(".capture-old")
    let fresh = directory.appendingPathComponent(".capture-fresh")
    try Data([1]).write(to: old)
    try Data([1]).write(to: fresh)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-61)], ofItemAtPath: old.path)
    FileCaptureTextHandoff(directory: directory).clearOnHelperLaunch()
    #expect(!FileManager.default.fileExists(atPath: old.path))
    #expect(FileManager.default.fileExists(atPath: fresh.path))
}
