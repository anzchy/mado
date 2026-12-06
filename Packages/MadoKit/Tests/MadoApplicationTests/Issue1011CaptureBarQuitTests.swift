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

// #1011 fix1 F2 / fix2 F1 (Quit removes the login item from the helper; a failed removal is logged) were removed by
// #1021: the helper cannot remove its own login item (error 22 on every call). Mado reconciles it instead; see
// Issue1021CaptureLoginReconciliationTests.
