import Foundation
import Testing
import MadoApplication

private final class LaunchMark1273: CaptureBackgroundLaunchMarkPort, @unchecked Sendable {
    private let lock = NSLock()
    private var marked = false
    private var writtenAt: Date?
    private var events: [String] = []
    var writable = true

    func write(now: Date) -> Bool {
        lock.withLock {
            events.append("write")
            if writable { marked = true; writtenAt = now }
            return writable
        }
    }

    func take(now: Date) -> Bool {
        lock.withLock {
            let result = marked
            marked = false
            return result
        }
    }

    func clear() { lock.withLock { events.append("clearAll"); marked = false } }
    /// #1273 fix1 F2: only the mark this write left.
    func clear(writtenAt: Date) {
        lock.withLock {
            events.append("clear")
            if writtenAt == self.writtenAt { marked = false }
        }
    }
    func record(_ event: String) { lock.withLock { events.append(event) } }
    var calls: [String] { lock.withLock { events } }
}

private struct LaunchFailed1273: Error {}

@Test(.timeLimit(.minutes(2))) func issue1273TableLaunchMarkMatrix() async throws {
    let helper = URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app")
    for kind in [CaptureTableRequest.Kind.setup, .image] {
        for running in [false, true] {
            for writable in [false, true] {
                for fails in [false, true] {
                    let mark = LaunchMark1273()
                    mark.writable = writable
                    let launcher = CaptureMadoLauncher(helperBundle: helper,
                        openInBackground: { _ in mark.record("open"); if fails { throw LaunchFailed1273() } },
                        textLaunchMark: mark, isRunning: { _ in running }, log: { _ in })
                    if !running && fails {
                        await #expect(throws: LaunchFailed1273.self) { try await launcher.deliverTableRequest(kind) }
                    } else {
                        try await launcher.deliverTableRequest(kind)
                    }
                    #expect(mark.calls == (running ? [] : fails && writable ? ["write", "open", "clear"] : ["write", "open"]))
                    #expect(mark.take(now: Date()) == (!running && writable && !fails))
                }
            }
        }
    }
}

@Test(.timeLimit(.minutes(2))) func issue1273TextThenTableShareOneLaunchMark() async throws {
    let mark = LaunchMark1273()
    let helper = URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app")
    let launcher = CaptureMadoLauncher(helperBundle: helper,
        openInBackground: { _ in mark.record("table") },
        openTextInBackground: { _ in mark.record("text") },
        textLaunchMark: mark, isRunning: { _ in false }, log: { _ in })
    try await launcher.deliverTextRequest()
    try await launcher.deliverTableRequest(.image)
    #expect(mark.calls == ["write", "text", "write", "table"])
    #expect(mark.take(now: Date()))
    #expect(!mark.take(now: Date()))
}
