import AppKit
import Darwin
import Testing
import MadoApplication

// #1290 fix2 (F1): turning the bar off in Settings, or Mado's launch with the switch off, does not cut off a Capture the
// user started before. The helper ends on its own once its admitted work has ended; Mado's process port asks it to
// terminate only after a named bound (`WorkspaceCaptureBarProcess.quitBound`) and force-terminates it after a further
// one. The same bound is the helper's own recovery for work that never ends: a quit it starts itself (the menus' Quit,
// the switch turned off) waits for admitted work at most `CaptureHelperTermination.selfQuitBound`. Both are tested on
// an injected clock: no test here waits seconds of real time.

// MARK: - The helper's own quits, in a child process, on a virtual clock

private let issue1290Fix2Start = ContinuousClock.now

private func issue1290Fix2Event(_ name: String) {
    let elapsed = ContinuousClock.now - issue1290Fix2Start
    let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    FileHandle.standardOutput.write(Data("issue1290-event \(name) \(ms)\n".utf8))
}

enum Issue1290Fix2Case: String, Sendable {
    case menuQuitWorkEndsAfterSixSeconds, menuQuitWorkNeverEnds, menuQuitNothingAdmitted, switchOffWorkNeverEnds
}

/// The helper's clock in the child: time moves only when the case advances it; due blocks run in deadline order.
private final class Issue1290Fix2Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: TimeInterval = 0
    private var pending: [(deadline: TimeInterval, body: @Sendable () -> Void)] = []

    var after: CaptureHelperTermination.After {
        { [self] seconds, body in lock.withLock { pending.append((now + seconds, body)) } }
    }

    func advance(to time: TimeInterval) {
        let due = lock.withLock { () -> [(deadline: TimeInterval, body: @Sendable () -> Void)] in
            now = time
            let due = pending.filter { $0.deadline <= time }.sorted { $0.deadline < $1.deadline }
            pending.removeAll { $0.deadline <= time }
            return due
        }
        issue1290Fix2Event("clock-\(Int(time * 10))")
        due.forEach { $0.body() }
    }
}

private actor Issue1290Fix2Switch: CaptureBarPreferencePort {
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) {
        self.enabled = enabled
        issue1290Fix2Event(enabled ? "switch-on" : "switch-off")
    }
}

@MainActor private final class Issue1290Fix2Item: CaptureStatusItemHandle {
    func remove() {}
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { false }
}

@MainActor private final class Issue1290Fix2ChildDelegate: NSObject, NSApplicationDelegate {
    private let scenario: Issue1290Fix2Case
    private let clock = Issue1290Fix2Clock()
    private let termination: CaptureHelperTermination
    private let bar: NSPanel
    private let quitBar: CaptureBarQuit
    private let lifecycle: CaptureHelperLifecycle
    private var collapse: CaptureBarCollapseController!
    private var kept: [CaptureAdmission] = []

    init(scenario: Issue1290Fix2Case) {
        self.scenario = scenario
        termination = CaptureHelperTermination.live(app: NSApp, queue: CaptureTextWithdrawalQueue(), after: clock.after)
        bar = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 20),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.alphaValue = 0
        let preferences = Issue1290Fix2Switch(enabled: scenario != .switchOffWorkNeverEnds)
        quitBar = CaptureBarQuit(preferences: preferences, exit: CaptureHelperExit(termination: termination))
        lifecycle = CaptureHelperLifecycle(preferences: preferences, exit: CaptureHelperExit(termination: termination))
        super.init()
        // As the helper's start(): Quit from either menu starts the quit at once and quits after the Captures.
        collapse = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290Fix2Item() },
                                                quit: { [quitBar] in Task { await quitBar.quit() } },
                                                quitChosen: { [termination] in termination.begin() },
                                                iconPoll: .milliseconds(1), iconSettle: .zero, iconNeverLeft: {})
        termination.attach(collapse)
        termination.willQuit = { [weak self] in
            self?.collapse.quitStarted()
            issue1290Fix2Event("will-quit")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        issue1290Fix2Event("launched")
        switch scenario {
        case .menuQuitWorkEndsAfterSixSeconds:
            guard let admission = collapse.admitCapture() else { return issue1290Fix2Event("refused") }
            clock.after(6) {
                Self.onMain {
                    issue1290Fix2Event("work-ended")
                    admission.end()
                }
            }
            later(0.1) { [self] in
                chooseQuit()
                clock.advance(to: 5.9)
                later(0.3) { [clock] in clock.advance(to: 6) }
            }
        case .menuQuitWorkNeverEnds:
            admitForGood()
            later(0.1) { [self] in
                chooseQuit()
                approachTheBound()
            }
        case .menuQuitNothingAdmitted:
            later(0.1) { [self] in chooseQuit() }
        case .switchOffWorkNeverEnds:
            admitForGood()
            later(0.1) { [self] in
                issue1290Fix2Event("switch-changed")
                Task { [lifecycle] in await lifecycle.switchChanged() }
                later(0.3) { [self] in approachTheBound() }
            }
        }
    }

    private func chooseQuit() {
        issue1290Fix2Event("quit-chosen")
        collapse.perform(.quit)
    }

    private func admitForGood() {
        if let admission = collapse.admitCapture() { kept.append(admission) }
    }

    /// Just short of the bound, a pause in real time in which nothing may end the helper, then the bound itself.
    private func approachTheBound() {
        clock.advance(to: CaptureHelperTermination.selfQuitBound - 0.1)
        later(0.3) { [clock] in
            issue1290Fix2Event("before-bound")
            clock.advance(to: CaptureHelperTermination.selfQuitBound)
        }
    }

    private func later(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
    }

    nonisolated private static func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        let main = CFRunLoopGetMain()
        CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated(body) }
        CFRunLoopWakeUp(main)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        issue1290Fix2Event("will-terminate")
    }
}

@_cdecl("mado_issue1290_fix2_child_main") public func issue1290Fix2ChildMain() {
    MainActor.assumeIsolated {
        guard let name = ProcessInfo.processInfo.environment["MADO_1290_CASE"],
              let scenario = Issue1290Fix2Case(rawValue: name) else { exit(70) }
        _ = issue1290Fix2Start
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Issue1290Fix2ChildDelegate(scenario: scenario)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        issue1290Fix2Event("run-returned")
        exit(0)
    }
}

private func issue1290Fix2Run(_ scenario: Issue1290Fix2Case) async throws -> Issue1290Run {
    try await issue1290RunChild(named: scenario.rawValue, entry: "mado_issue1290_fix2_child_main")
}

// The menu's Quit while a Capture runs for 6 s: the Capture is not cut off; the quit goes on once it has ended.
@Test(.timeLimit(.minutes(1))) func issue1290Fix2MenuQuitWaitsForWorkThatEndsAfterSixSeconds() async throws {
    let run = try await issue1290Fix2Run(.menuQuitWorkEndsAfterSixSeconds)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("quit-chosen", "clock-59"))
    #expect(run.before("clock-59", "clock-60"))
    #expect(run.before("clock-60", "switch-off"), "nothing may quit before the Capture has ended")
    #expect(run.before("work-ended", "switch-off"))
    #expect(run.before("switch-off", "will-terminate"))
}

// The menu's Quit while a Capture never ends: the helper waits for it up to the bound, not past it, then ends.
@Test(.timeLimit(.minutes(1))) func issue1290Fix2MenuQuitEndsAtTheBoundWhenWorkNeverEnds() async throws {
    let run = try await issue1290Fix2Run(.menuQuitWorkNeverEnds)
    #expect(!run.hung, "a Capture that never ends must not hold the menu's Quit for ever")
    #expect(run.quitCleanly)
    #expect(run.before("quit-chosen", "will-quit"))
    #expect(run.before("before-bound", "switch-off"), "the helper must not quit before the bound")
    #expect(run.before("switch-off", "will-terminate"))
}

// The menu's Quit with nothing admitted goes at once: the clock never moves.
@Test(.timeLimit(.minutes(1))) func issue1290Fix2MenuQuitWithNothingAdmittedGoesAtOnce() async throws {
    let run = try await issue1290Fix2Run(.menuQuitNothingAdmitted)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("switch-off", "will-terminate"))
    #expect(!run.names().contains { $0.hasPrefix("clock-") })
}

// The switch turned off in Settings while a Capture never ends: the same bound, then the helper ends by itself.
@Test(.timeLimit(.minutes(1))) func issue1290Fix2SwitchOffEndsAtTheBoundWhenWorkNeverEnds() async throws {
    let run = try await issue1290Fix2Run(.switchOffWorkNeverEnds)
    #expect(!run.hung, "a Capture that never ends must not hold the switch's quit for ever")
    #expect(run.quitCleanly)
    #expect(run.before("will-quit", "before-bound"))
    #expect(run.before("before-bound", "will-terminate"), "the helper must not quit before the bound")
}

// MARK: - Mado's process port, on an injected clock

/// One quitting helper (PID 7). `goneAt`: the virtual time its own quit ends; nil: never. `endsOn`: whether the
/// terminate request (false) or the force-terminate (true) ends it; nil: neither.
@MainActor private final class Issue1290Fix2Helpers {
    var running: Set<Int32>
    private(set) var elapsed: Duration = .zero
    private(set) var terminations: [(force: Bool, at: Duration)] = []
    private(set) var opens = 0
    let goneAt: Duration?
    let endsOn: Bool?
    /// Yields at every sleep, so other work on the main actor can interleave as with real time.
    let yields: Bool

    init(running: Set<Int32> = [7], goneAt: Duration?, endsOn: Bool? = nil, yields: Bool = false) {
        self.running = running
        self.goneAt = goneAt
        self.endsOn = endsOn
        self.yields = yields
    }

    func port(helper: URL) -> WorkspaceCaptureBarProcess {
        WorkspaceCaptureBarProcess(helperURL: helper, isRunning: { [unowned self] in !running.isEmpty },
                                   open: { [unowned self] _ in
                                       opens += 1
                                       running.insert(100 + Int32(opens))
                                   },
                                   running: { [unowned self] in running },
                                   sleep: { [unowned self] duration in
                                       elapsed += duration
                                       if let goneAt, elapsed >= goneAt { running.remove(7) }
                                       if yields { await Task.yield() }
                                   },
                                   terminate: { [unowned self] force in
                                       terminations.append((force, elapsed))
                                       if let endsOn, force || !endsOn { running.remove(7) }
                                   })
    }
}

private actor Issue1290Fix2Preferences: CaptureBarPreferencePort {
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) { self.enabled = enabled }
}

private func issue1290Fix2Helper() throws -> URL {
    let helper = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290fix2-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
    return helper
}

// The port's bound is the helper's own: neither ends the other's wait early.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2ThePortWaitsAsLongAsTheHelper() {
    #expect(WorkspaceCaptureBarProcess.quitBound == .seconds(30))
    #expect(WorkspaceCaptureBarProcess.quitBound == .seconds(CaptureHelperTermination.selfQuitBound))
}

// A helper finishing a Capture for 6 s after the switch went off is not asked to terminate.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2StopDoesNotTerminateWorkThatEndsAfterSixSeconds() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: .seconds(6))
    try await helpers.port(helper: helper).stopCaptureBar()
    #expect(helpers.terminations.isEmpty)
    #expect(helpers.elapsed == .seconds(6))
    #expect(helpers.running.isEmpty)
}

// Work that never ends: the terminate request comes at the bound, not before; the helper's answer ends it.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2StopTerminatesAtTheBoundWhenWorkNeverEnds() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: nil, endsOn: false)
    try await helpers.port(helper: helper).stopCaptureBar()
    #expect(helpers.terminations.map(\.force) == [false])
    #expect(helpers.terminations.first?.at == WorkspaceCaptureBarProcess.quitBound)
    #expect(helpers.running.isEmpty)
}

// A helper that does not answer the terminate request is force-terminated after the further bound.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2StopForceTerminatesAHelperThatDoesNotAnswer() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: nil, endsOn: true)
    try await helpers.port(helper: helper).stopCaptureBar()
    #expect(helpers.terminations.map(\.force) == [false, true])
    #expect(helpers.terminations.map(\.at) == [WorkspaceCaptureBarProcess.quitBound,
                                               WorkspaceCaptureBarProcess.quitBound
                                                   + WorkspaceCaptureBarProcess.terminateBound])
    #expect(helpers.running.isEmpty)
}

// A helper that survives even that: the stop fails after its last bound; it does not wait for ever.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2StopFailsWhenTheHelperSurvives() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: nil)
    await #expect(throws: WorkspaceCaptureBarProcess.Failure.didNotExit) {
        try await helpers.port(helper: helper).stopCaptureBar()
    }
    #expect(helpers.terminations.map(\.force) == [false, true])
    #expect(helpers.elapsed == WorkspaceCaptureBarProcess.quitBound + WorkspaceCaptureBarProcess.terminateBound
        + WorkspaceCaptureBarProcess.forceBound)
}

// No helper running: the stop returns at once.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2StopWithNoHelperReturnsAtOnce() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(running: [], goneAt: nil)
    try await helpers.port(helper: helper).stopCaptureBar()
    #expect(helpers.terminations.isEmpty)
    #expect(helpers.elapsed == .zero)
}

// Mado's launch with the switch off (`restoreOnMadoLaunch`) stops a helper the same way: a 6-second Capture is not cut.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2LaunchWithTheSwitchOffDoesNotCutAShortCapture() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: .seconds(6))
    let control = CaptureBarControl(preferences: Issue1290Fix2Preferences(enabled: false),
                                    process: helpers.port(helper: helper))
    try await control.restoreOnMadoLaunch()
    #expect(helpers.terminations.isEmpty)
    #expect(helpers.running.isEmpty)
    #expect(helpers.opens == 0)
}

// Off, then on again while the old helper still finishes its Capture: the on waits behind the off, nothing is
// terminated, and one bar runs at the end.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix2OnAgainDuringTheWaitEndsWithOneBar() async throws {
    let helper = try issue1290Fix2Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let helpers = Issue1290Fix2Helpers(goneAt: .seconds(6), yields: true)
    let preferences = Issue1290Fix2Preferences(enabled: true)
    let control = CaptureBarControl(preferences: preferences, process: helpers.port(helper: helper))
    let off = Task { try await control.setEnabled(false) }
    while helpers.elapsed < .seconds(1) { await Task.yield() }
    let on = Task { try await control.setEnabled(true) }
    try await off.value
    try await on.value
    #expect(helpers.terminations.isEmpty)
    #expect(helpers.opens == 1)
    #expect(helpers.running == [101], "exactly one bar runs: the new one")
    #expect(await preferences.isCaptureBarEnabled())
}
