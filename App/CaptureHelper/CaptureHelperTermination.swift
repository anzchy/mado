import AppKit
import MadoApplication

/// The Capture Bar helper's one place that decides how it quits (#1290). Every quit the helper starts itself (the
/// menus' Quit Capture Bar, the switch turned off in Settings, a launch that must not run) calls `quit()`; AppKit's
/// `applicationShouldTerminate` calls `shouldTerminate()`; the menus' Quit chosen while Captures run calls `begin()`.
///
/// A Capture the user started before the quit is finished, not cut off (#1290 fix1). `work` returns once the admitted
/// Captures, their handoffs and thumbnail saves have ended (the collapse controller's admission count, `attach`). A quit
/// the helper starts waits for that work, then for pending cloud text withdrawals (#1252) at most `withdrawalBound`
/// seconds. A quit from outside (log out, the system's Quit, Mado's fallback terminate) waits for both together, at most
/// `withdrawalBound` seconds from when it arrived. From the first quit on, `isQuitting` is true: it is the one check
/// everything that shows, writes or starts something asks.
///
/// Those quits start inside main-actor tasks. `NSApp.terminate` there, answered "later", waits in a nested run loop that
/// does not drain the main queue, so a reply from a main-actor task (or `DispatchQueue.main.async`) never runs: the
/// helper hung (#1290). So a quit the helper starts waits first and then calls `terminate` from a run loop block, which
/// AppKit answers "now"; a quit from outside is answered "later" and its reply, too, comes from a run loop block.
@MainActor final class CaptureHelperTermination {
    typealias Drain = @Sendable () async -> Void
    typealias Work = @MainActor @Sendable () async -> Void
    /// Runs the block once, after the given seconds, on any thread: the helper's clock (#1290 fix2), injected in tests.
    typealias After = @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void

    /// The longest a quit waits for pending withdrawals (#1252), and a quit from outside for work and withdrawals.
    nonisolated static let withdrawalBound: TimeInterval = 2
    /// The longest a quit the helper starts itself waits for the user's admitted work (#1290 fix2).
    nonisolated static let selfQuitBound: TimeInterval = 30
    /// The real clock.
    nonisolated static let wallClock: After = { seconds, body in
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: body)
    }

    /// running → started (`begin`: the UI is gone, nothing new starts) → waiting (the process will end) → drained.
    private enum State { case running, started, waiting, drained }

    private let app: NSApplication
    private let drain: Drain
    private let after: After
    /// Told once, when the first quit starts: the bar and its panels go and no new Capture starts.
    var willQuit: @MainActor () -> Void = {}
    /// Returns once the user's admitted work has ended: Captures, their handoffs and thumbnail saves (#1290 fix1). The
    /// helper sets it to the collapse controller's admission count.
    var work: Work = {}
    private var state = State.running
    /// A quit from outside was answered "later" and waits for its reply.
    private var replyOwed = false
    /// The bounded wait of a quit from outside is running.
    private var outsideWaits = false

    /// True from the moment any quit starts (#1290 fix1): the one check everything that shows, writes or starts asks.
    var isQuitting: Bool { state != .running }

    /// `drain` waits for the withdrawals, bounded on its own.
    init(app: NSApplication, drain: @escaping Drain, after: @escaping After = wallClock) {
        self.app = app
        self.drain = drain
        self.after = after
    }

    /// The helper's drain: the withdrawal queue (the shared one in the helper), bounded.
    static func live(app: NSApplication = .shared, queue: CaptureTextWithdrawalQueue = .shared,
                     after: @escaping After = wallClock) -> CaptureHelperTermination {
        CaptureHelperTermination(app: app, drain: {
            await CaptureTextQuitDrain.wait(atMost: withdrawalBound, queue: queue)
        }, after: after)
    }

    /// The collapse controller's admissions are the work every quit waits for (#1290 fix1).
    func attach(_ collapse: CaptureBarCollapseController) {
        work = { [weak collapse] in await collapse?.whenIdle() }
    }

    /// A quit has started without ending the process yet (the menu's Quit while Captures run): what `willQuit` does
    /// happens now. Later calls do nothing.
    func begin() {
        guard state == .running else { return }
        state = .started
        willQuit()
    }

    /// A quit the helper starts itself. A second one, while the first waits, changes nothing. The user's work is waited
    /// for to its end, as the menu's Quit always did; then the withdrawals, bounded.
    func quit() {
        guard state == .running || state == .started else { return }
        begin()
        state = .waiting
        let work = work
        let drain = drain
        Task.detached { [self] in
            await work()
            await drain()
            Self.onMainRunLoop { self.finish() }
        }
    }

    /// `applicationShouldTerminate`: "now" once the wait is over (the helper's own quit), otherwise "later".
    func shouldTerminate() -> NSApplication.TerminateReply {
        if state == .drained { return .terminateNow }
        begin()
        state = .waiting
        replyOwed = true
        waitFromOutside()
        return .terminateLater
    }

    /// Work and withdrawals together, at most the bound from now; a self-started quit already waiting may end first.
    private func waitFromOutside() {
        guard !outsideWaits else { return }
        outsideWaits = true
        let work = work
        let drain = drain
        let after = after
        Task.detached { [self] in
            await Self.within(Self.withdrawalBound, after: after) {
                async let withdrawn: Void = drain()
                await work()
                await withdrawn
            }
            Self.onMainRunLoop { self.finish() }
        }
    }

    /// Ends the process once: the owed reply, or a terminate that `shouldTerminate()` answers "now".
    private func finish() {
        guard state != .drained else { return }
        state = .drained
        if replyOwed {
            replyOwed = false
            app.reply(toApplicationShouldTerminate: true)
        } else {
            app.terminate(nil)
        }
    }

    /// Returns when `body` does or after `seconds`, whichever comes first; `body` is not cancelled.
    nonisolated private static func within(_ seconds: TimeInterval, after: After,
                                           _ body: @escaping @Sendable () async -> Void) async {
        await withCheckedContinuation { continuation in
            let gate = OnceGate(continuation)
            Task.detached { await body(); gate.open() }
            after(seconds) { gate.open() }
        }
    }

    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func open() {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume()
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
        do {
            let value = try await body()
            guard !termination.isQuitting else { return }
            await show(value)
        } catch {
            guard !termination.isQuitting else { return }
            failed(error)
        }
    }
}
