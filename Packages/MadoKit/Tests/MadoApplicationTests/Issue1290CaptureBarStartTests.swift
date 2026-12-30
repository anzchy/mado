import Testing
import MadoApplication

// #1290 fix1 F2: turning the bar on while the helper that was turned off (or quit from its menu) is still quitting
// ends with one running bar. The start waits for that helper to be gone, reads the switch again, then launches; if it
// cannot, the switch goes back off and the error reaches Settings.

private actor Issue1290Fix1Switch: CaptureBarPreferencePort {
    private var enabled: Bool
    private(set) var writes: [Bool] = []
    init(_ enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) {
        self.enabled = enabled
        writes.append(enabled)
    }
}

/// Helper processes as the process port sees them: a start launches one only when none runs (as
/// `WorkspaceCaptureBarProcess`), a stop ends them all.
private actor Issue1290Fix1Processes: CaptureBarProcessPort {
    private(set) var running: Set<Int32>
    private(set) var events: [String] = []
    private var next: Int32 = 100
    /// Whether the helpers waited for go during the wait.
    private var leave: Bool
    /// Runs during the wait, as the quitting helper's own Quit writing the switch off.
    private var duringWait: (@Sendable () async -> Void)?

    init(running: Set<Int32>, leave: Bool = true, duringWait: (@Sendable () async -> Void)? = nil) {
        self.running = running
        self.leave = leave
        self.duringWait = duringWait
    }

    func startCaptureBar() {
        events.append("start")
        guard running.isEmpty else { return }
        running.insert(next)
        events.append("launched \(next)")
        next += 1
    }

    func stopCaptureBar() {
        events.append("stop")
        running.removeAll()
    }

    func runningCaptureBars() -> Set<Int32> {
        events.append("running")
        return running
    }

    func waitUntilGone(_ processes: Set<Int32>) async -> Bool {
        events.append("wait \(processes.sorted())")
        await duringWait?()
        guard leave else { return false }
        running.subtract(processes)
        return true
    }
}

@Test(.timeLimit(.minutes(2))) func issue1290Fix1TurningOnWhileTheOldHelperQuitsWaitsThenLaunchesOne() async throws {
    let preferences = Issue1290Fix1Switch(false)
    let processes = Issue1290Fix1Processes(running: [7])
    let control = CaptureBarControl(preferences: preferences, process: processes)
    try await control.setEnabled(true)
    #expect(await processes.events == ["running", "wait [7]", "start", "launched 100"])
    #expect(await processes.running == [100])
    #expect(await preferences.isCaptureBarEnabled())
}

@Test(.timeLimit(.minutes(2))) func issue1290Fix1TurningOnAfterTheOldHelperLeftLaunchesAtOnce() async throws {
    let preferences = Issue1290Fix1Switch(false)
    let processes = Issue1290Fix1Processes(running: [])
    let control = CaptureBarControl(preferences: preferences, process: processes)
    try await control.setEnabled(true)
    #expect(await processes.events == ["running", "start", "launched 100"])
    #expect(await processes.running == [100])
}

@Test(.timeLimit(.minutes(2))) func issue1290Fix1TurningOnWhenTheOldHelperStaysTurnsTheSwitchBackOff() async throws {
    let preferences = Issue1290Fix1Switch(false)
    let processes = Issue1290Fix1Processes(running: [7], leave: false)
    let control = CaptureBarControl(preferences: preferences, process: processes)
    await #expect(throws: CaptureBarControlError.previousHelperStillRunning) { try await control.setEnabled(true) }
    #expect(await processes.events == ["running", "wait [7]"])
    #expect(!(await preferences.isCaptureBarEnabled()))
    #expect(await preferences.writes == [true, false])
}

// The switch is read again after the wait: the quitting helper's own Quit wrote it off meanwhile, so no bar starts
// and the switch stays off.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1TheQuittingHelpersOwnQuitIsReadAgainAfterTheWait() async throws {
    let preferences = Issue1290Fix1Switch(false)
    let processes = Issue1290Fix1Processes(running: [7], duringWait: { await preferences.setCaptureBarEnabled(false) })
    let control = CaptureBarControl(preferences: preferences, process: processes)
    await #expect(throws: CaptureBarControlError.switchTurnedOff) { try await control.setEnabled(true) }
    #expect(await processes.events == ["running", "wait [7]"])
    #expect(!(await preferences.isCaptureBarEnabled()))
}

// A helper running while the switch was already on is the live bar (Mado's launch, a login item): nothing waits.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1ALiveHelperIsNotWaitedFor() async throws {
    let preferences = Issue1290Fix1Switch(true)
    let processes = Issue1290Fix1Processes(running: [7])
    let control = CaptureBarControl(preferences: preferences, process: processes)
    try await control.setEnabled(true)
    try await control.restoreOnMadoLaunch()
    #expect(await processes.events == ["start", "start"])
    #expect(await processes.running == [7])
}

// On, off, on through Settings, and on again after the helper's own Quit while it still runs: one bar each time.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1OnOffOnEndsWithOneBar() async throws {
    let preferences = Issue1290Fix1Switch(false)
    let processes = Issue1290Fix1Processes(running: [])
    let control = CaptureBarControl(preferences: preferences, process: processes)
    try await control.setEnabled(true)
    try await control.setEnabled(false)
    try await control.setEnabled(true)
    #expect(await processes.running == [101])
    // The bar's Quit: the helper writes the switch off and is still running when the user turns it on.
    await preferences.setCaptureBarEnabled(false)
    try await control.setEnabled(true)
    #expect(await processes.running == [102])
    #expect(await processes.events == ["running", "start", "launched 100", "stop", "running", "start", "launched 101",
                                       "running", "wait [101]", "start", "launched 102"])
    #expect(await preferences.isCaptureBarEnabled())
}

private struct Issue1290Fix1BlindProcess: CaptureBarProcessPort {
    func startCaptureBar() {}
    func stopCaptureBar() {}
}

// A port that cannot see processes waits for nothing.
@Test(.timeLimit(.minutes(2))) func issue1290Fix1APortThatCannotSeeProcessesWaitsForNothing() async {
    let port = Issue1290Fix1BlindProcess()
    #expect(await port.runningCaptureBars().isEmpty)
    #expect(await port.waitUntilGone([7]))
}
