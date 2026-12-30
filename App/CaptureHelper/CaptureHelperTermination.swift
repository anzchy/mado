import AppKit
import MadoApplication

/// The Capture Bar helper's one place that decides how it quits (#1290). Every quit the helper starts itself (the
/// menus' Quit Capture Bar, the switch turned off in Settings, a launch that must not run) calls `quit()`; AppKit's
/// `applicationShouldTerminate` calls `shouldTerminate()`. Pending cloud text withdrawals (#1252) are waited for, at
/// most `withdrawalBound` seconds, before the process ends.
@MainActor final class CaptureHelperTermination {
    typealias Drain = @Sendable () async -> Void

    /// The longest a quit waits for pending withdrawals (#1252).
    nonisolated static let withdrawalBound: TimeInterval = 2

    private let app: NSApplication
    private let drain: Drain
    /// Told once, when the first quit starts: the bar and its panels go and no new Capture starts.
    var willQuit: @MainActor () -> Void = {}
    private var terminationPending = false

    init(app: NSApplication, drain: @escaping Drain) {
        self.app = app
        self.drain = drain
    }

    /// The helper's drain: the withdrawal queue (the shared one in the helper), bounded.
    static func live(app: NSApplication = .shared,
                     queue: CaptureTextWithdrawalQueue = .shared) -> CaptureHelperTermination {
        CaptureHelperTermination(app: app, drain: {
            await CaptureTextQuitDrain.wait(atMost: withdrawalBound, queue: queue)
        })
    }

    /// A quit the helper starts itself.
    func quit() { app.terminate(nil) }

    /// `applicationShouldTerminate`.
    func shouldTerminate() -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        willQuit()
        Task {
            await drain()
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// The exit port for `CaptureBarQuit` and `CaptureHelperLifecycle`: both quit through the shared termination.
@MainActor final class CaptureHelperExit: CaptureBarExitPort {
    private let termination: CaptureHelperTermination
    init(termination: CaptureHelperTermination) { self.termination = termination }
    func exitCaptureBar() { termination.quit() }
}
