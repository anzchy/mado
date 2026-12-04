import Foundation
import Testing
@testable import MadoApplication

// #1011 AC-1: Quit Capture Bar from the collapsed icon's menu turns the shared switch off, then asks the helper to exit
// once (owner on #984: 「Quit turns the switch off」). Only the helper's ports take part: Mado need not be running.

/// One shared timeline for both ports, so the order of the switch write and the exit request is observable.
private actor QuitTimeline {
    private(set) var events: [String] = []
    func note(_ event: String) { events.append(event) }
}

private actor QuitSwitch: CaptureBarPreferencePort {
    private let timeline: QuitTimeline
    private var enabled: Bool
    private(set) var writes: [Bool] = []
    init(enabled: Bool, timeline: QuitTimeline) {
        self.enabled = enabled
        self.timeline = timeline
    }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ value: Bool) async {
        enabled = value
        writes.append(value)
        await timeline.note("switch=\(value)")
    }
}

private actor QuitExit: CaptureBarExitPort {
    private let timeline: QuitTimeline
    private let preferences: QuitSwitch
    private(set) var requests = 0
    /// The switch as the exit request found it.
    private(set) var switchAtExit: [Bool] = []
    init(timeline: QuitTimeline, preferences: QuitSwitch) {
        self.timeline = timeline
        self.preferences = preferences
    }
    func exitCaptureBar() async {
        requests += 1
        switchAtExit.append(await preferences.isCaptureBarEnabled())
        await timeline.note("exit")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitTurnsTheSwitchOffBeforeAskingToExitOnce() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)
    let quit = CaptureBarQuit(preferences: preferences, exit: exit)

    await quit.quit()

    #expect(await timeline.events == ["switch=false", "exit"])
    #expect(await exit.switchAtExit == [false])
    #expect(await exit.requests == 1)
    #expect(await preferences.isCaptureBarEnabled() == false)
    #expect(await preferences.writes == [false])
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitChosenTwiceExitsOnceAndNeverTurnsTheSwitchBackOn() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)
    let quit = CaptureBarQuit(preferences: preferences, exit: exit)

    async let first: Void = quit.quit()
    async let second: Void = quit.quit()
    _ = await (first, second)
    await quit.quit()

    #expect(await exit.requests == 1)
    #expect(await preferences.writes.allSatisfy { $0 == false })
    #expect(await preferences.writes.isEmpty == false)
    #expect(await preferences.isCaptureBarEnabled() == false)
    #expect(await timeline.events.last == "exit")
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitWithTheSwitchAlreadyOffStillExits() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: false, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)

    await CaptureBarQuit(preferences: preferences, exit: exit).quit()

    #expect(await exit.requests == 1)
    #expect(await exit.switchAtExit == [false])
    #expect(await preferences.writes.contains(true) == false)
}

// #1011 fix1 F2 (owner: Quit == turning the switch off): Quit also removes the login item, as Settings' switch does,
// after the switch is off and before the exit. A failed removal still exits with the switch off; Settings then shows
// its existing removal-failed row.
private actor QuitLoginItem: CaptureLoginItemPort {
    private let timeline: QuitTimeline
    private let fails: Bool
    private(set) var unregisters = 0
    init(timeline: QuitTimeline, fails: Bool = false) {
        self.timeline = timeline
        self.fails = fails
    }
    struct Refused: Error {}
    func status() -> CaptureLoginItemStatus { .enabled }
    func register() {}
    func unregister() async throws {
        unregisters += 1
        await timeline.note("unregister")
        if fails { throw Refused() }
    }
    func openLoginItemsSettings() {}
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitRemovesTheLoginItemAfterTheSwitchAndBeforeTheExit() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)
    let login = QuitLoginItem(timeline: timeline)

    await CaptureBarQuit(preferences: preferences, exit: exit, loginItem: login).quit()

    #expect(await timeline.events == ["switch=false", "unregister", "exit"])
    #expect(await login.unregisters == 1)
    #expect(await exit.requests == 1)
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitStillExitsWithTheSwitchOffWhenTheLoginItemStays() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)
    let login = QuitLoginItem(timeline: timeline, fails: true)

    await CaptureBarQuit(preferences: preferences, exit: exit, loginItem: login).quit()

    #expect(await timeline.events == ["switch=false", "unregister", "exit"])
    #expect(await exit.switchAtExit == [false])
    #expect(await preferences.writes == [false])
    #expect(await exit.requests == 1)
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitChosenAgainDoesNotRemoveTheLoginItemTwice() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let exit = QuitExit(timeline: timeline, preferences: preferences)
    let login = QuitLoginItem(timeline: timeline)
    let quit = CaptureBarQuit(preferences: preferences, exit: exit, loginItem: login)

    async let first: Void = quit.quit()
    async let second: Void = quit.quit()
    _ = await (first, second)
    await quit.quit()

    #expect(await login.unregisters == 1)
    #expect(await exit.requests == 1)
    #expect(await timeline.events == ["switch=false", "unregister", "exit"])
}

// #1011 fix2 F1: a login item the helper could not remove is reported (the helper logs the error type), so a device
// run and the field can see it; Quit still exits once with the switch off. A removal that works reports nothing.
private final class RemovalFailures: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [any Error] = []
    func report(_ error: any Error) { lock.withLock { errors.append(error) } }
    var reported: [any Error] { lock.withLock { errors } }
}

/// The exit request, noting how many failures had been reported by then.
private actor ReportingExit: CaptureBarExitPort {
    private let failures: RemovalFailures
    private(set) var reportedAtExit: [Int] = []
    init(failures: RemovalFailures) { self.failures = failures }
    func exitCaptureBar() { reportedAtExit.append(failures.reported.count) }
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitReportsALoginItemItCouldNotRemoveBeforeTheExit() async {
    let timeline = QuitTimeline()
    let preferences = QuitSwitch(enabled: true, timeline: timeline)
    let failures = RemovalFailures()
    let exit = ReportingExit(failures: failures)
    let login = QuitLoginItem(timeline: timeline, fails: true)
    let quit = CaptureBarQuit(preferences: preferences, exit: exit, loginItem: login,
                              removalFailed: { failures.report($0) })

    await quit.quit()
    await quit.quit()

    #expect(failures.reported.count == 1)
    #expect(failures.reported.first is QuitLoginItem.Refused)
    #expect(await exit.reportedAtExit == [1])
    #expect(await login.unregisters == 1)
    #expect(await preferences.writes == [false])
}

@Test(.timeLimit(.minutes(2))) func issue1011QuitReportsNothingWhenTheLoginItemIsRemovedOrAbsent() async {
    for login in [QuitLoginItem(timeline: QuitTimeline()), nil] {
        let preferences = QuitSwitch(enabled: true, timeline: QuitTimeline())
        let failures = RemovalFailures()
        let exit = ReportingExit(failures: failures)

        await CaptureBarQuit(preferences: preferences, exit: exit, loginItem: login,
                             removalFailed: { failures.report($0) }).quit()

        #expect(failures.reported.isEmpty)
        #expect(await exit.reportedAtExit == [0])
        #expect(await preferences.writes == [false])
    }
}
