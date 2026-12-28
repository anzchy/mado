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
    queue.enqueue { store.withdraw(UUID(), now: Date()) }
    let start = ContinuousClock.now
    await CaptureTextQuitDrain.wait(atMost: 2, queue: queue)
    #expect(start.duration(to: .now) >= .seconds(2))
    #expect(start.duration(to: .now) < .seconds(2.5))
    flock(fd, LOCK_UN)
    close(fd)
    await queue.drain()
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3QuitWaitsForWriteWithoutHeldLock() async {
    let queue = CaptureTextWithdrawalQueue()
    let write = Task.detached { () -> Bool in
        try? await Task.sleep(for: .milliseconds(120))
        return true
    }
    queue.trackWrite(write)
    let start = ContinuousClock.now
    await CaptureTextQuitDrain.wait(atMost: 2, queue: queue)
    #expect(start.duration(to: .now) >= .milliseconds(100))
    #expect(start.duration(to: .now) < .seconds(2))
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
