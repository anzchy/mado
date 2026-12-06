import Foundation
import Testing
@testable import MadoApplication

// #1021 (device B1): the helper cannot remove its own login item (`SMAppService.loginItem(identifier:)` from the helper
// fails with error 22 whether or not the item is registered). Mado reconciles instead: with the shared switch off, a
// login item still registered is removed on Mado's launch and whenever Settings reads the row; nothing registered
// means no removal is asked for, so nothing can fail or be logged.

private actor Switch: CaptureBarPreferencePort {
    var enabled: Bool
    init(_ enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ value: Bool) { enabled = value }
}

private actor Login: CaptureLoginItemPort {
    struct Refused: Error {}
    private(set) var current: CaptureLoginItemStatus
    private(set) var unregisters = 0
    private var refusals: Int
    /// `refusals`: how many removals are refused before one succeeds.
    init(_ status: CaptureLoginItemStatus, refusals: Int = 0) {
        current = status
        self.refusals = refusals
    }
    func status() -> CaptureLoginItemStatus { current }
    func register() { current = .enabled }
    func unregister() throws {
        unregisters += 1
        if refusals > 0 {
            refusals -= 1
            throw Refused()
        }
        current = .notRegistered
    }
    func openLoginItemsSettings() {}
}

private actor Process: CaptureBarProcessPort {
    private(set) var stops = 0
    private(set) var starts = 0
    func startCaptureBar() { starts += 1 }
    func stopCaptureBar() { stops += 1 }
}

// WI-1: the reconciliation itself.

@Test(.timeLimit(.minutes(2))) func issue1021ReconcileRemovesARegisteredItemWhenTheSwitchIsOff() async {
    for registered: CaptureLoginItemStatus in [.enabled, .requiresApproval] {
        let login = Login(registered)
        let status = await CaptureLoginReconciliation.reconcile(loginItem: login, preferences: Switch(false))
        #expect(await login.unregisters == 1, "\(registered)")
        #expect(status == .notRegistered, "\(registered)")
        #expect(await login.current == .notRegistered, "\(registered)")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1021ReconcileAsksNothingWhenNothingIsRegistered() async {
    for absent: CaptureLoginItemStatus in [.notRegistered, .notFound] {
        let login = Login(absent)
        let status = await CaptureLoginReconciliation.reconcile(loginItem: login, preferences: Switch(false))
        #expect(await login.unregisters == 0, "\(absent)")
        #expect(status == absent, "\(absent)")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1021ReconcileKeepsTheItemWhileTheSwitchIsOn() async {
    for status: CaptureLoginItemStatus in [.enabled, .requiresApproval, .notRegistered] {
        let login = Login(status)
        let after = await CaptureLoginReconciliation.reconcile(loginItem: login, preferences: Switch(true))
        #expect(await login.unregisters == 0, "\(status)")
        #expect(after == status, "\(status)")
    }
}

@Test(.timeLimit(.minutes(2))) func issue1021ReconcileReportsTheItemStillRegisteredWhenRemovalIsRefused() async {
    // The refusal is not thrown: the status read after it shows Settings' existing removal-failed row and its Retry.
    let login = Login(.enabled, refusals: 1)
    let first = await CaptureLoginReconciliation.reconcile(loginItem: login, preferences: Switch(false))
    #expect(first == .enabled)
    #expect(await login.unregisters == 1)
    #expect(CaptureLoginPresentation.make(status: first, barEnabled: false).removalFailed)
    // The next read (Mado's next launch, Settings shown again) tries once more and succeeds.
    let second = await CaptureLoginReconciliation.reconcile(loginItem: login, preferences: Switch(false))
    #expect(second == .notRegistered)
    #expect(await login.unregisters == 2)
}

@Test(.timeLimit(.minutes(2))) func issue1021MadoLaunchWithTheSwitchOffRemovesALeftLoginItem() async throws {
    let login = Login(.enabled)
    let process = Process()
    let control = CaptureBarControl(preferences: Switch(false), process: process, loginItem: login)
    try await control.restoreOnMadoLaunch()
    #expect(await login.unregisters == 1)
    #expect(await login.current == .notRegistered)
    #expect(await process.stops == 1)
    #expect(await process.starts == 0)
}

@Test(.timeLimit(.minutes(2))) func issue1021MadoLaunchLeavesTheLoginItemAloneWhenNothingIsLeftOrTheBarIsOn() async throws {
    let absent = Login(.notRegistered)
    try await CaptureBarControl(preferences: Switch(false), process: Process(), loginItem: absent).restoreOnMadoLaunch()
    #expect(await absent.unregisters == 0)

    let wanted = Login(.enabled)
    let process = Process()
    try await CaptureBarControl(preferences: Switch(true), process: process, loginItem: wanted).restoreOnMadoLaunch()
    #expect(await wanted.unregisters == 0)
    #expect(await wanted.current == .enabled)
    #expect(await process.starts == 1)
}

@Test(.timeLimit(.minutes(2))) func issue1021MadoLaunchStillRestoresWhenTheRemovalIsRefused() async throws {
    let login = Login(.enabled, refusals: 1)
    let process = Process()
    try await CaptureBarControl(preferences: Switch(false), process: process, loginItem: login).restoreOnMadoLaunch()
    #expect(await login.unregisters == 1)
    #expect(await login.current == .enabled)
    #expect(await process.stops == 1)
}

// WI-2: the helper's Quit no longer touches the login item; it turns the switch off, tells Settings, then exits.

/// One lock-guarded timeline: the switch write, the announcement (a synchronous Darwin post in the helper) and the exit
/// request all note into it, so their order is exact.
private final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    func note(_ event: String) { lock.withLock { log.append(event) } }
    var events: [String] { lock.withLock { log } }
}

private actor TimedSwitch: CaptureBarPreferencePort {
    let timeline: Timeline
    var enabled = true
    init(_ timeline: Timeline) { self.timeline = timeline }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ value: Bool) {
        enabled = value
        timeline.note("switch=\(value)")
    }
}

private actor TimedExit: CaptureBarExitPort {
    let timeline: Timeline
    init(_ timeline: Timeline) { self.timeline = timeline }
    func exitCaptureBar() { timeline.note("exit") }
}

@Test(.timeLimit(.minutes(2))) func issue1021QuitAnnouncesTheSwitchOffBeforeTheExitOnce() async {
    let timeline = Timeline()
    let quit = CaptureBarQuit(preferences: TimedSwitch(timeline), exit: TimedExit(timeline),
                              announce: { timeline.note("announce") })

    async let first: Void = quit.quit()
    async let second: Void = quit.quit()
    _ = await (first, second)
    await quit.quit()

    #expect(timeline.events == ["switch=false", "announce", "exit"])
}
