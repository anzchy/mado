import AppKit
import Foundation
import Testing
import MadoApplication

// #967 (device run v003-batch-1129, finding 3): the thumbnail's 识别表格 with cloud recognition off showed the setup
// dialog, and cancelling it left the Mado viewer in front of the browser. The image request had brought a running
// Mado forward (an activating open, which also reopens it), so Mado and its viewer were active under the dialog. The
// dialog is on Mado's non-activating host panel, as for ⌃⌥5's setup request; no table request may bring Mado
// forward, so cancelling leaves the user where they were. A Mado that is not running is still launched in the
// background with the hand-off argument (no viewer, no activation).

private final class Calls967: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    func add(_ call: String) { lock.withLock { log.append(call) } }
    var calls: [String] { lock.withLock { log } }
}

private func launcher967(running: Bool, calls: Calls967) -> CaptureMadoLauncher {
    CaptureMadoLauncher(
        helperBundle: URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app"),
        openFile: { _, _ in calls.add("file") },
        openApp: { calls.add("forward \($0.path)") },
        openInBackground: { calls.add("background \($0.path)") },
        isRunning: { _ in running }, log: { _ in })
}

@Test(.timeLimit(.minutes(2))) func issue967NoTableRequestBringsMadoForward() async throws {
    for kind in [CaptureTableRequest.Kind.setup, .image] {
        let running = Calls967()
        try await launcher967(running: true, calls: running).deliverTableRequest(kind)
        #expect(running.calls.isEmpty, "a running Mado has the notification; \(kind.rawValue) must not activate it")
        let cold = Calls967()
        try await launcher967(running: false, calls: cold).deliverTableRequest(kind)
        #expect(cold.calls == ["background /Applications/Mado.app"],
                "cold \(kind.rawValue): the hand-off launch only, no viewer and no activation")
    }
    let configuration = CaptureMadoLauncher.backgroundConfiguration()
    #expect(configuration.activates == false)
    #expect(configuration.arguments == [CaptureTableHandoff.launchArgument])
}
