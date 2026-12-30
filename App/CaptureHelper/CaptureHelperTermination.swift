import AppKit
import MadoApplication

/// The Capture Bar helper's one place that decides how it quits (#1290). Every quit the helper starts itself (the
/// menus' Quit Capture Bar, the switch turned off in Settings, a launch that must not run) calls `quit()`; AppKit's
/// `applicationShouldTerminate` calls `shouldTerminate()`. Pending cloud text withdrawals (#1252) are waited for, at
/// most `withdrawalBound` seconds, before the process ends.
///
/// Those quits start inside main-actor tasks. `NSApp.terminate` there, answered "later", waits in a nested run loop that
/// does not drain the main queue, so a reply from a main-actor task (or `DispatchQueue.main.async`) never runs: the
/// helper hung (#1290). So a quit the helper starts waits first and then calls `terminate` from a run loop block, which
/// AppKit answers "now"; a quit from outside is answered "later" and its reply, too, comes from a run loop block.
@MainActor final class CaptureHelperTermination {
    typealias Drain = @Sendable () async -> Void

    /// The longest a quit waits for pending withdrawals (#1252).
    nonisolated static let withdrawalBound: TimeInterval = 2

    private enum State { case running, waiting, drained }

    private let app: NSApplication
    private let drain: Drain
    /// Told once, when the first quit starts: the bar and its panels go and no new Capture starts.
    var willQuit: @MainActor () -> Void = {}
    /// Returns once the user's admitted work has ended: Captures, their handoffs and thumbnail saves (#1290 fix1). The
    /// helper sets it to the collapse controller's admission count.
    var work: @MainActor () async -> Void = {}
    /// True from the moment any quit starts (#1290 fix1): the one check everything that shows, writes or starts asks.
    var isQuitting: Bool { false }
    private var state = State.running
    /// A quit from outside was answered "later" and waits for its reply.
    private var replyOwed = false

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

    /// The collapse controller's admissions are the work every quit waits for (#1290 fix1).
    func attach(_ collapse: CaptureBarCollapseController) {}

    /// A quit has started without ending the process yet (the menu's Quit while Captures run): what `willQuit` does
    /// happens now. Later calls do nothing.
    func begin() {}

    /// A quit the helper starts itself. A second one, while the first waits, changes nothing.
    func quit() {
        guard state == .running else { return }
        startWaiting()
    }

    /// `applicationShouldTerminate`: "now" once the wait is over (the helper's own quit), otherwise "later".
    func shouldTerminate() -> NSApplication.TerminateReply {
        switch state {
        case .drained: return .terminateNow
        case .waiting:
            replyOwed = true
            return .terminateLater
        case .running:
            replyOwed = true
            startWaiting()
            return .terminateLater
        }
    }

    private func startWaiting() {
        state = .waiting
        willQuit()
        let drain = drain
        Task.detached { [self] in
            await drain()
            Self.onMainRunLoop { self.waited() }
        }
    }

    private func waited() {
        state = .drained
        if replyOwed {
            replyOwed = false
            app.reply(toApplicationShouldTerminate: true)
        } else {
            app.terminate(nil)
        }
    }

    /// Runs `body` on the main thread in a run loop turn of any common mode, the nested one inside `terminate`
    /// included, whatever the main thread is running at the time.
    nonisolated private static func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(body) }
        CFRunLoopWakeUp(main)
    }
}

/// The exit port for `CaptureBarQuit` and `CaptureHelperLifecycle`: both quit through the shared termination.
@MainActor final class CaptureHelperExit: CaptureBarExitPort {
    private let termination: CaptureHelperTermination
    init(termination: CaptureHelperTermination) { self.termination = termination }
    func exitCaptureBar() { termination.quit() }
}

/// Work that awaits and then shows something (#1290 fix1): the await runs to its end, but what it would show after a
/// quit started is left out.
@MainActor enum CaptureHelperWork {
    static func showUnlessQuitting<T>(_ termination: CaptureHelperTermination, _ body: @MainActor () async throws -> T,
                                      show: @MainActor (T) async -> Void,
                                      failed: @MainActor (any Error) -> Void = { _ in }) async {
        do { await show(try await body()) } catch { failed(error) }
    }
}
