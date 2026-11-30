import AppKit
import Foundation
import Testing
import MadoApplication

// #879 fix1 WI-2 (opus F1): the thumbnail's 识别表格 and the text panel's 按表格重新识别 make an image request the
// first contact with Mado. A Mado that is not running is then launched as #878's setup request launches it: in the
// background, with the hand-off argument, so it shows no viewer and does not activate until it has a sheet to show.
// A running Mado has the Darwin notification and comes forward for its sheets, as before.

private final class Calls879L: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    func add(_ call: String) { lock.withLock { log.append(call) } }
    var calls: [String] { lock.withLock { log } }
}

private func launcher879L(running: Bool, calls: Calls879L) -> CaptureMadoLauncher {
    CaptureMadoLauncher(
        helperBundle: URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app"),
        openFile: { _, _ in calls.add("file") },
        openApp: { calls.add("forward \($0.path)") },
        openInBackground: { calls.add("background \($0.path)") },
        isRunning: { _ in running }, log: { _ in })
}

@Test(.timeLimit(.minutes(2))) func issue879ImageRequestLaunchesAMadoThatIsNotRunningInTheBackground() async throws {
    let cold = Calls879L()
    try await launcher879L(running: false, calls: cold).deliverTableRequest(.image)
    #expect(cold.calls == ["background /Applications/Mado.app"], "no viewer, no activation: the hand-off launch")
    let running = Calls879L()
    try await launcher879L(running: true, calls: running).deliverTableRequest(.image)
    #expect(running.calls == ["forward /Applications/Mado.app"], "a running Mado comes forward for its sheets")
}
