import Foundation
import Testing
@testable import MadoApplication

// #1021 fix1 (audit M2, L4). Settings' refreshes (build, select, show, key, the Darwin signals), its login switch and
// Retry, and CaptureBarControl's bar-off and Mado-launch paths all reach the one login item. Through
// `CaptureLoginItemSerializer` they run one at a time; a removal waiting for its turn joins one already waiting, and the
// switch and the status are read again right before the removal, so an older removal never undoes a newer enable.
// `reconcile(barEnabled:)` takes the switch value the refresh read once (L4).

private actor Switch: CaptureBarPreferencePort {
    var enabled: Bool
    init(_ enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ value: Bool) { enabled = value }
}

/// A login item whose first removal stays open until `release()`, as a slow `SMAppService.unregister()` would.
private actor HeldLogin: CaptureLoginItemPort {
    private(set) var current: CaptureLoginItemStatus
    private(set) var unregisters = 0
    private(set) var statusReads = 0
    private(set) var events: [String] = []
    private var gate: CheckedContinuation<Void, Never>?
    private var holdNext: Bool

    init(_ status: CaptureLoginItemStatus, hold: Bool = true) {
        current = status
        holdNext = hold
    }
    func status() -> CaptureLoginItemStatus {
        statusReads += 1
        return current
    }
    func register() {
        events.append("register")
        current = .enabled
    }
    func unregister() async {
        unregisters += 1
        events.append("unregister")
        if holdNext {
            holdNext = false
            await withCheckedContinuation { gate = $0 }
        }
        current = .notRegistered
    }
    func isHeld() -> Bool { gate != nil }
    func release() {
        gate?.resume()
        gate = nil
    }
    func openLoginItemsSettings() {}
}

/// Polls until `condition` holds or about two seconds pass.
private func eventually(_ condition: () async -> Bool) async {
    for _ in 0..<200 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@Test(.timeLimit(.minutes(2))) func issue1021OverlappingReconcilesRemoveTheLoginItemOnce() async {
    let login = HeldLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login)
    let bar = Switch(false)
    let first = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    await eventually { await login.isHeld() }
    #expect(await login.isHeld())

    // Two more refreshes while the first removal is still open: they wait, and the second joins the first waiting one.
    let second = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    await eventually { await serial.pendingWaiters() == 1 }
    let third = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(await serial.pendingWaiters() == 1)

    await login.release()
    #expect(await first.value == .notRegistered)
    #expect(await second.value == .notRegistered)
    #expect(await third.value == .notRegistered)
    #expect(await login.unregisters == 1)
    // The first reads before and after its removal; the joined pair read once and find nothing to remove.
    #expect(await login.statusReads == 3)
}

@Test(.timeLimit(.minutes(2))) func issue1021AnOlderRemovalNeverUndoesANewerEnable() async {
    let login = HeldLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login)
    let bar = Switch(false)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    await eventually { await login.isHeld() }

    // While that removal is open, the user turns the bar on and Start at Login on; then a refresh that read the switch
    // before the flip asks for a removal.
    await bar.setCaptureBarEnabled(true)
    let enable = Task { try await serial.register() }
    await eventually { await serial.pendingWaiters() == 1 }
    let stale = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    await eventually { await serial.pendingWaiters() == 2 }
    #expect(await serial.pendingWaiters() == 2)

    await login.release()
    _ = await removal.value
    try? await enable.value
    #expect(await stale.value == .enabled)
    #expect(await login.events == ["unregister", "register"])
    #expect(await login.unregisters == 1)
    #expect(await login.current == .enabled)
}

@Test(.timeLimit(.minutes(2))) func issue1021ALoginSwitchOffWaitsForTheRemovalInProgress() async {
    let login = HeldLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: Switch(false)) }
    await eventually { await login.isHeld() }
    let off = Task { try await serial.unregister() }
    await eventually { await serial.pendingWaiters() == 1 }
    #expect(await serial.pendingWaiters() == 1)
    #expect(await login.unregisters == 1)
    await login.release()
    _ = await removal.value
    try? await off.value
    #expect(await login.unregisters == 2)
    #expect(await serial.status() == .notRegistered)
}

@Test(.timeLimit(.minutes(2))) func issue1021ReconcileUsesTheSwitchValueItIsGivenAndChecksItAgain() async {
    let ports: [@Sendable (HeldLogin) -> any CaptureLoginItemPort] = [{ $0 }, { CaptureLoginItemSerializer($0) }]
    for (index, make) in ports.enumerated() {
        // The refresh read the bar on: no removal, whatever the switch says now; the row pairs on with this status.
        var login = HeldLogin(.enabled, hold: false)
        #expect(await make(login).reconcile(barEnabled: true, preferences: Switch(false)) == .enabled, "\(index)")
        #expect(await login.unregisters == 0, "\(index)")

        // The refresh read the bar off but it is on again now: no removal.
        login = HeldLogin(.enabled, hold: false)
        #expect(await make(login).reconcile(barEnabled: false, preferences: Switch(true)) == .enabled, "\(index)")
        #expect(await login.unregisters == 0, "\(index)")

        // Off both times: removed.
        login = HeldLogin(.requiresApproval, hold: false)
        #expect(await make(login).reconcile(barEnabled: false, preferences: Switch(false)) == .notRegistered, "\(index)")
        #expect(await login.unregisters == 1, "\(index)")
    }
}

private actor OpensSettings: CaptureLoginItemPort {
    private(set) var opened = 0
    func status() -> CaptureLoginItemStatus { .notRegistered }
    func register() {}
    func unregister() {}
    func openLoginItemsSettings() { opened += 1 }
}

@Test(.timeLimit(.minutes(2))) func issue1021SerializerStillOpensLoginItemsSettings() async {
    // The System Settings link changes nothing, so it does not wait for a removal in progress.
    let base = OpensSettings()
    await CaptureLoginItemSerializer(base).openLoginItemsSettings()
    #expect(await base.opened == 1)
}
