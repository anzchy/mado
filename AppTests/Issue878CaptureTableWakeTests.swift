import AppKit
import Foundation
import Testing
import MadoApplication

// #878 fix1 WI-3 (opus F1): the region selection must sit over the user's content, so nothing brings Mado forward
// before it. A setup request reaches a running Mado by the Darwin notification alone; a Mado that is not running is
// launched in the background, with the hand-off argument, and shows no viewer and does not activate. Mado activates
// itself only when it has a sheet to show. #967: the image request after the selection does not bring Mado forward
// either; its sheets go on the non-activating host panel, so cancelling one leaves the user where they were.

private final class Calls878W: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    func add(_ call: String) { lock.withLock { log.append(call) } }
    var calls: [String] { lock.withLock { log } }
}

private let helper878W = URL(fileURLWithPath: "/Applications/Mado.app/Contents/Library/LoginItems/MadoCaptureHelper.app")

private func launcher878W(running: Bool, calls: Calls878W, helper: URL = helper878W) -> CaptureMadoLauncher {
    CaptureMadoLauncher(helperBundle: helper, openFile: { _, _ in calls.add("file") },
                        openApp: { calls.add("forward \($0.path)") },
                        openInBackground: { calls.add("background \($0.path)") },
                        isRunning: { _ in running }, log: { _ in })
}

@Test(.timeLimit(.minutes(2))) func issue878SetupRequestNeverBringsMadoForward() async throws {
    let running = Calls878W()
    try await launcher878W(running: true, calls: running).deliverTableRequest(.setup)
    #expect(running.calls.isEmpty, "a running Mado has the notification already")
    let cold = Calls878W()
    try await launcher878W(running: false, calls: cold).deliverTableRequest(.setup)
    #expect(cold.calls == ["background /Applications/Mado.app"])
    let configuration = CaptureMadoLauncher.backgroundConfiguration()
    #expect(configuration.activates == false)
    #expect(configuration.arguments == [CaptureTableHandoff.launchArgument])
}

@Test(.timeLimit(.minutes(2))) func issue878ImageRequestLeavesARunningMadoInactiveAndNeedsTheContainingApp() async throws {
    let calls = Calls878W()
    try await launcher878W(running: true, calls: calls).deliverTableRequest(.image)
    #expect(calls.calls.isEmpty, "#967: a running Mado has the notification; the image request does not activate it")
    let loose = Calls878W()
    let missing = launcher878W(running: false, calls: loose,
                               helper: URL(fileURLWithPath: "/Applications/MadoCaptureHelper.app"))
    await #expect(throws: CaptureMadoLauncher.Failure.madoNotFound) { try await missing.deliverTableRequest(.setup) }
    await #expect(throws: CaptureMadoLauncher.Failure.madoNotFound) { try await missing.deliverTableRequest(.image) }
    #expect(loose.calls.isEmpty)
}

@Test(.timeLimit(.minutes(2))) func issue878MadoRecognisesAHandoffLaunch() {
    #expect(CaptureTableHandoff.isHandoffLaunch(["/Applications/Mado.app/Contents/MacOS/Mado",
                                                 CaptureTableHandoff.launchArgument]))
    #expect(!CaptureTableHandoff.isHandoffLaunch(["/Applications/Mado.app/Contents/MacOS/Mado"]))
    #expect(!CaptureTableHandoff.isHandoffLaunch(["/Applications/Mado.app/Contents/MacOS/Mado", "-NSDocumentRevisionsDebugMode", "YES"]))
}
