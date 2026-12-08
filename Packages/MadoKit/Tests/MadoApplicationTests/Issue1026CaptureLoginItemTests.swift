import Foundation
import Testing
@testable import MadoApplication

// #1026 (CAP-01, #1021 confirm audit rows 1-3). `CaptureLoginItemSerializer` hardening:
// 1. a system call that never returns cannot park every later login-item call: each call waits at most its bound and
//    then gets a refusal (register/unregister throw `CaptureLoginItemError.timedOut`);
// 2. a queued caller that is cancelled never touches the service, and a coalesced removal whose every waiter is gone
//    is dropped rather than run by a detached task;
// 3. the bar switch write is ordered with the serialiser: a bar-on write overlapping a removal never ends with the bar
//    on and the login item removed.
// Every wait here is on controlled continuations: the bound is a `ManualDeadline` the test fires, and the polling
// helper yields instead of sleeping, so a RED run fails by assertion instead of hanging.

/// The bar switch. A held read returns the value the switch had when the read began, as a read that landed just
/// before a concurrent write would.
private actor BarSwitch: CaptureBarPreferencePort {
    private(set) var enabled: Bool
    private var holdRead = false
    private var heldRead: CheckedContinuation<Void, Never>?
    private var holdWrite = false
    private var heldWrite: CheckedContinuation<Void, Never>?

    init(_ enabled: Bool) { self.enabled = enabled }

    func isCaptureBarEnabled() async -> Bool {
        let value = enabled
        if holdRead {
            holdRead = false
            await withCheckedContinuation { heldRead = $0 }
        }
        return value
    }
    /// A held write commits its value only when released; reads meanwhile report the old value.
    func setCaptureBarEnabled(_ value: Bool) async {
        if holdWrite {
            holdWrite = false
            await withCheckedContinuation { heldWrite = $0 }
        }
        enabled = value
    }
    func holdNextRead() { holdRead = true }
    func readIsHeld() -> Bool { heldRead != nil }
    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }
    func holdNextWrite() { holdWrite = true }
    func writeIsHeld() -> Bool { heldWrite != nil }
    func releaseWrite() {
        heldWrite?.resume()
        heldWrite = nil
    }
}

/// A login item whose named calls stay open until `release(_:)`, as an `SMAppService` call that does not return would.
/// `mutations` records each register/unregister when it starts. A held status read returns the status it read when
/// it began. `failRegister`: register throws (after its hold) and leaves the status unchanged.
private actor GatedLogin: CaptureLoginItemPort {
    struct Refused: Error {}

    private(set) var current: CaptureLoginItemStatus
    private(set) var mutations: [String] = []
    private var holds: Set<String>
    private var held: [String: CheckedContinuation<Void, Never>] = [:]
    private let failRegister: Bool

    init(_ status: CaptureLoginItemStatus, hold: Set<String> = [], failRegister: Bool = false) {
        current = status
        holds = hold
        self.failRegister = failRegister
    }
    func status() async -> CaptureLoginItemStatus {
        let value = current
        await pause("status")
        return value
    }
    func register() async throws {
        mutations.append("register")
        await pause("register")
        if failRegister { throw Refused() }
        current = .enabled
    }
    func unregister() async {
        mutations.append("unregister")
        await pause("unregister")
        current = .notRegistered
    }
    func openLoginItemsSettings() {}

    private func pause(_ call: String) async {
        guard holds.remove(call) != nil else { return }
        await withCheckedContinuation { held[call] = $0 }
    }
    func hold(_ call: String) { holds.insert(call) }
    func isHeld(_ call: String) -> Bool { held[call] != nil }
    func release(_ call: String) { held.removeValue(forKey: call)?.resume() }
}

/// The bound, under the test's control: every `elapse()` parks until `fire()`.
private final class ManualDeadline: CaptureLoginDeadline, @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var cancelledEarly: Set<Int> = []
    private var next = 0

    var waiting: Int { lock.withLock { parked.count } }

    func elapse() async throws {
        let id = lock.withLock {
            next += 1
            return next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelled = lock.withLock {
                    if cancelledEarly.remove(id) != nil { return true }
                    parked[id] = continuation
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = lock.withLock {
                let parkedOne = parked.removeValue(forKey: id)
                if parkedOne == nil { cancelledEarly.insert(id) }
                return parkedOne
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func fire() {
        let all = lock.withLock {
            let all = Array(parked.values)
            parked = [:]
            return all
        }
        for continuation in all { continuation.resume() }
    }
}

private struct NoProcess: CaptureBarProcessPort {
    func startCaptureBar() {}
    func stopCaptureBar() {}
}

/// How each background call ended, by name.
private actor Outcomes {
    private var values: [String: String] = [:]
    func put(_ key: String, _ value: String) { values[key] = value }
    func value(_ key: String) -> String? { values[key] }
    func has(_ keys: [String]) -> Bool { keys.allSatisfy { values[$0] != nil } }
}

private func outcome(_ call: @Sendable () async throws -> Void) async -> String {
    do {
        try await call()
        return "ok"
    } catch let error as CaptureLoginItemError {
        return error == .timedOut ? "timedOut" : "other"
    } catch is CancellationError {
        return "cancelled"
    } catch {
        return "other"
    }
}

/// Yields until `condition` holds; gives up after many turns (no clock), so a missing behaviour fails by assertion.
private func turns(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<200_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

/// The serialiser's log lines.
private final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }
    func add(_ line: String) { lock.withLock { lines.append(line) } }
}

// MARK: - 1. A hung system call is bounded

@Test(.timeLimit(.minutes(2))) func issue1026HungUnregisterDoesNotParkLaterCalls() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let out = Outcomes()

    Task { await out.put("hung", await outcome { try await serial.unregister() }) }
    #expect(await turns { await login.isHeld("unregister") })
    Task { await out.put("register", await outcome { try await serial.register() }) }
    #expect(await turns { await serial.pendingWaiters() == 1 })
    Task { await out.put("status", "\(await serial.status())") }

    // Each of the three calls is waiting for its bound; the bound passes.
    #expect(await turns { clock.waiting == 3 })
    clock.fire()
    #expect(await turns { await out.has(["status", "register"]) })
    #expect(await out.value("hung") == "timedOut")
    #expect(await out.value("register") == "timedOut")
    // A read is never refused: it reads the system's status without waiting for the hung call.
    #expect(await out.value("status") == "enabled")
    #expect(await login.mutations == ["unregister"])

    // The hung call finally returns. The register that was refused never runs; a new call works again.
    await login.release("unregister")
    #expect(await turns { await login.current == .notRegistered })
    #expect(await turns { await serial.pendingWaiters() == 0 })
    let fresh = await outcome { try await serial.register() }
    #expect(fresh == "ok")
    #expect(await login.mutations == ["unregister", "register"])
    #expect(await serial.status() == .enabled)
}

@Test(.timeLimit(.minutes(2))) func issue1026HungRemovalReturnsTheStatusAfterTheBound() async {
    // The holder is a reconcile removal: its caller gets the status it can read rather than waiting for ever, and a
    // queued register is refused instead of parked behind it.
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let out = Outcomes()

    Task { await out.put("removal", "\(await serial.reconcile(barEnabled: false, preferences: BarSwitch(false)))") }
    #expect(await turns { await login.isHeld("unregister") })
    Task { await out.put("register", await outcome { try await serial.register() }) }
    #expect(await turns { clock.waiting == 2 })
    clock.fire()
    #expect(await turns { await out.has(["removal", "register"]) })
    #expect(await out.value("removal") == "enabled")
    #expect(await out.value("register") == "timedOut")
    await login.release("unregister")
    #expect(await turns { await login.current == .notRegistered })
    #expect(await turns { await serial.pendingWaiters() == 0 })
    #expect(await login.mutations == ["unregister"])
}

// MARK: - 2. Cancellation

@Test(.timeLimit(.minutes(2))) func issue1026CancelledQueuedCallsLeaveTheServiceUntouched() async {
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let out = Outcomes()

    Task { await out.put("first", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    let queuedRegister = Task { await out.put("register", await outcome { try await serial.register() }) }
    #expect(await turns { await serial.pendingWaiters() == 1 })
    let queuedUnregister = Task { await out.put("unregister", await outcome { try await serial.unregister() }) }
    #expect(await turns { await serial.pendingWaiters() == 2 })

    queuedRegister.cancel()
    queuedUnregister.cancel()
    // Both callers return at once, while the first register is still open.
    #expect(await turns { await out.has(["register", "unregister"]) })
    #expect(await out.value("register") == "cancelled")
    #expect(await out.value("unregister") == "cancelled")
    #expect(await serial.pendingWaiters() == 0)

    await login.release("register")
    #expect(await turns { await out.value("first") != nil })
    // A status read queued after them runs after their turns would have come.
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == ["register"])
}

@Test(.timeLimit(.minutes(2))) func issue1026CancellingTheSoleWaiterDropsItsRemoval() async {
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let out = Outcomes()

    Task { await out.put("enable", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    let refresh = Task { await out.put("refresh", "\(await serial.reconcile(barEnabled: false, preferences: BarSwitch(false)))") }
    #expect(await turns { await serial.pendingWaiters() == 1 })

    refresh.cancel()
    #expect(await turns { await out.value("refresh") != nil })
    #expect(await serial.pendingWaiters() == 0)

    // The register finishes; nothing removes the item it added.
    await login.release("register")
    #expect(await turns { await out.value("enable") != nil })
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == ["register"])
}

@Test(.timeLimit(.minutes(2))) func issue1026CancellingOneOfTwoJoinedWaitersKeepsTheRemoval() async {
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    let out = Outcomes()

    Task { await out.put("enable", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    let first = Task { await out.put("first", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await serial.pendingWaiters() == 1 })
    Task { await out.put("second", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    // The second caller has joined the waiting removal before the first one leaves.
    #expect(await turns { await serial.pendingCallers() == 2 })
    #expect(await serial.pendingWaiters() == 1)
    first.cancel()
    #expect(await turns { await out.value("first") != nil })
    #expect(await serial.pendingWaiters() == 1)

    await login.release("register")
    #expect(await turns { await out.value("second") != nil })
    #expect(await out.value("second") == "notRegistered")
    #expect(await login.mutations == ["register", "unregister"])
}

// MARK: - 3. The bar switch write is ordered with removals

@Test(.timeLimit(.minutes(2))) func issue1026BarOnDuringTheRemovalKeepsTheLoginItem() async {
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await turns { await login.isHeld("unregister") })

    // The user turns the bar on while the system is removing the item; the write is not held up by the removal.
    await serial.setCaptureBarEnabled(true, preferences: bar)
    #expect(await bar.enabled)
    await login.release("unregister")

    #expect(await removal.value == .enabled)
    #expect(await bar.enabled)
    #expect(await login.current == .enabled)
    #expect(await login.mutations == ["unregister", "register"])
}

@Test(.timeLimit(.minutes(2))) func issue1026BarOnRightAfterTheSwitchCheckKeepsTheLoginItem() async {
    // The removal's switch check read off just before the write landed: the removal goes ahead, then sees the write.
    let login = GatedLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    await bar.holdNextRead()
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await turns { await bar.readIsHeld() })

    await serial.setCaptureBarEnabled(true, preferences: bar)
    await bar.releaseRead()

    #expect(await removal.value == .enabled)
    #expect(await bar.enabled)
    #expect(await login.current == .enabled)
}

@Test(.timeLimit(.minutes(2))) func issue1026CaptureBarControlBarOnDuringARemovalKeepsTheLoginItem() async throws {
    // The same race through the real write path: CaptureBarControl turning the bar on.
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    let control = CaptureBarControl(preferences: bar, process: NoProcess(), loginItem: serial)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await turns { await login.isHeld("unregister") })

    try await control.setEnabled(true)
    await login.release("unregister")

    _ = await removal.value
    #expect(await bar.enabled)
    #expect(await login.current == .enabled)
}

@Test(.timeLimit(.minutes(2))) func issue1026BarOnThenOffDuringTheRemovalStillRemoves() async {
    // Only the switch's final value counts: on and then off again during the removal leaves the item removed.
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await turns { await login.isHeld("unregister") })

    await serial.setCaptureBarEnabled(true, preferences: bar)
    await serial.setCaptureBarEnabled(false, preferences: bar)
    await login.release("unregister")

    #expect(await removal.value == .notRegistered)
    #expect(await login.mutations == ["unregister"])
}

@Test(.timeLimit(.minutes(2))) func issue1026DefaultBoundIsAFewSeconds() {
    #expect(CaptureLoginSleepDeadline().bound == .seconds(10))
}

// MARK: - fix round 1 (i1026-audit1)

// F1: the removal re-checks its callers after its read-only checks; with none left it starts no unregister.

@Test(.timeLimit(.minutes(2))) func issue1026CancellingTheSoleCallerDuringTheSwitchCheckStartsNoRemoval() async {
    let login = GatedLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    await bar.holdNextRead()
    let out = Outcomes()
    let refresh = Task { await out.put("refresh", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await bar.readIsHeld() })

    refresh.cancel()
    #expect(await turns { await out.value("refresh") != nil })
    #expect(await out.value("refresh") == "enabled")
    await bar.releaseRead()
    // A status read queued now runs after the removal's turn has ended.
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == [])
}

@Test(.timeLimit(.minutes(2))) func issue1026TheSoleCallerTimingOutDuringTheSwitchCheckStartsNoRemoval() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let bar = BarSwitch(false)
    await bar.holdNextRead()
    let out = Outcomes()
    Task { await out.put("refresh", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await bar.readIsHeld() })
    #expect(await turns { clock.waiting == 1 })

    clock.fire()
    #expect(await turns { await out.value("refresh") != nil })
    #expect(await out.value("refresh") == "enabled")
    await bar.releaseRead()
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == [])
}

@Test(.timeLimit(.minutes(2))) func issue1026TheLastJoinedCallerLeavingDuringTheSwitchCheckStartsNoRemoval() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let bar = BarSwitch(false)
    let out = Outcomes()
    Task { await out.put("enable", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    let first = Task { await out.put("first", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await serial.pendingCallers() == 1 })
    Task { await out.put("second", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await serial.pendingCallers() == 2 })
    #expect(await serial.pendingWaiters() == 1)

    // The register returns; the joined removal starts and its switch read is held.
    await bar.holdNextRead()
    await login.release("register")
    #expect(await turns { await bar.readIsHeld() })
    first.cancel()
    #expect(await turns { await out.value("first") != nil })
    // The last caller reaches its bound while the read is still held.
    #expect(await turns { await out.value("enable") != nil && clock.waiting == 1 })
    clock.fire()
    #expect(await turns { await out.value("second") != nil })
    await bar.releaseRead()
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == ["register"])
}

// F2: a bar-on write still uncommitted when the unregister returns gets its login item back once it commits.

@Test(.timeLimit(.minutes(2))) func issue1026BarOnWriteCommittingAfterTheRemovalGetsItsLoginItemBack() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let bar = BarSwitch(false)
    let out = Outcomes()
    Task { await out.put("removal", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await login.isHeld("unregister") })
    #expect(await turns { clock.waiting == 1 })

    // The user turns the bar on; the preference write has started but not committed (reads still say off).
    await bar.holdNextWrite()
    let write = Task { await serial.setCaptureBarEnabled(true, preferences: bar) }
    #expect(await turns { await bar.writeIsHeld() })
    await login.release("unregister")
    #expect(await turns { await login.current == .notRegistered })
    // The refresh's caller is done (answered or refused) before the write commits.
    clock.fire()
    #expect(await turns { await out.value("removal") != nil })
    #expect(await bar.enabled == false)

    await bar.releaseWrite()
    await write.value
    #expect(await bar.enabled)
    #expect(await turns { await login.current == .enabled })
    #expect(await login.mutations == ["unregister", "register"])
}

// M1: past the bound, the status fallback is bounded too and answers conservatively.

@Test(.timeLimit(.minutes(2))) func issue1026AHungStatusFallbackReturnsTheLastStatusRead() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled, hold: ["unregister"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let out = Outcomes()
    #expect(await serial.status() == .enabled)
    Task { await out.put("hung", await outcome { try await serial.unregister() }) }
    #expect(await turns { await login.isHeld("unregister") })
    await login.hold("status")
    Task { await out.put("status", "\(await serial.status())") }
    #expect(await turns { clock.waiting == 2 })

    clock.fire()
    #expect(await turns { await out.value("hung") != nil })
    // The fallback read is held as well; it gets its own bound.
    #expect(await turns { await login.isHeld("status") && clock.waiting == 1 })
    clock.fire()
    #expect(await turns { await out.value("status") != nil })
    #expect(await out.value("status") == "enabled")

    await login.release("status")
    await login.release("unregister")
    #expect(await turns { await serial.pendingWaiters() == 0 })
    #expect(await turns { await login.current == .notRegistered })
}

@Test(.timeLimit(.minutes(2))) func issue1026AHungReconcileFallbackReportsTheRemovalAsNotDone() async {
    // Nothing was read before: a refused reconcile says the item may still be registered (Settings' removal-failed
    // row and its Retry) rather than claiming a removal it cannot confirm.
    let clock = ManualDeadline()
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let out = Outcomes()
    Task { await out.put("enable", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    await login.hold("status")
    Task { await out.put("refresh", "\(await serial.reconcile(barEnabled: false, preferences: BarSwitch(false)))") }
    #expect(await turns { clock.waiting == 2 })

    clock.fire()
    #expect(await turns { await login.isHeld("status") && clock.waiting == 1 })
    clock.fire()
    #expect(await turns { await out.value("refresh") != nil })
    #expect(await out.value("refresh") == "enabled")

    await login.release("status")
    await login.release("register")
    #expect(await turns { await serial.pendingWaiters() == 0 })
    #expect(await turns { await login.current == .enabled })
    #expect(await login.mutations == ["register"])
}

// M2: a refused call can still take effect later; when it does, the serialiser logs it.

@Test(.timeLimit(.minutes(2))) func issue1026ARefusedCallThatFinishesLaterIsLogged() async {
    let clock = ManualDeadline()
    let lines = LogLines()
    let login = GatedLogin(.notRegistered, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock, log: { lines.add($0) })
    let out = Outcomes()
    Task { await out.put("enable", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    #expect(await turns { clock.waiting == 1 })
    clock.fire()
    #expect(await turns { await out.value("enable") != nil })
    #expect(await out.value("enable") == "timedOut")
    #expect(lines.all.isEmpty)

    await login.release("register")
    #expect(await turns { lines.all.count == 1 })
    #expect(lines.all.first?.contains("register") == true)
    // A call answered in time logs nothing.
    #expect(await outcome { try await serial.unregister() } == "ok")
    #expect(lines.all.count == 1)
}

// Missing cases (opus M3); these pass before the fix too.

@Test(.timeLimit(.minutes(2))) func issue1026ARemovalWhoseJoinedCallersAllTimeOutIsSkipped() async {
    let clock = ManualDeadline()
    let login = GatedLogin(.enabled, hold: ["register"])
    let serial = CaptureLoginItemSerializer(login, deadline: clock)
    let out = Outcomes()
    Task { await out.put("hung", await outcome { try await serial.register() }) }
    #expect(await turns { await login.isHeld("register") })
    Task { await out.put("first", "\(await serial.reconcile(barEnabled: false, preferences: BarSwitch(false)))") }
    Task { await out.put("second", "\(await serial.reconcile(barEnabled: false, preferences: BarSwitch(false)))") }
    #expect(await turns { await serial.pendingCallers() == 2 })
    #expect(await serial.pendingWaiters() == 1)
    #expect(await turns { clock.waiting == 3 })

    clock.fire()
    #expect(await turns { await out.has(["hung", "first", "second"]) })
    #expect(await serial.pendingWaiters() == 0)
    await login.release("register")
    #expect(await serial.status() == .enabled)
    #expect(await login.mutations == ["register"])
}

@Test(.timeLimit(.minutes(2))) func issue1026ARefreshAfterTheRemovalStartedQueuesAFreshCheck() async {
    let login = GatedLogin(.enabled)
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    await bar.holdNextRead()
    let out = Outcomes()
    Task { await out.put("first", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    #expect(await turns { await bar.readIsHeld() })
    Task { await out.put("second", "\(await serial.reconcile(barEnabled: false, preferences: bar))") }
    // It does not join the removal in progress: it waits as a call of its own.
    #expect(await turns { await serial.pendingWaiters() == 1 })
    #expect(await serial.pendingCallers() == 1)

    await bar.releaseRead()
    #expect(await turns { await out.has(["first", "second"]) })
    #expect(await out.value("first") == "notRegistered")
    #expect(await out.value("second") == "notRegistered")
    #expect(await login.mutations == ["unregister"])
}

@Test(.timeLimit(.minutes(2))) func issue1026AFailedRestoreReportsTheItemRemoved() async {
    let login = GatedLogin(.enabled, hold: ["unregister"], failRegister: true)
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    let removal = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await turns { await login.isHeld("unregister") })
    await serial.setCaptureBarEnabled(true, preferences: bar)
    await login.release("unregister")

    #expect(await removal.value == .notRegistered)
    #expect(await login.mutations == ["unregister", "register"])
    #expect(await bar.enabled)
}

@Test(.timeLimit(.minutes(2))) func issue1026AnOnWriteWithNothingRemovedRegistersNothing() async {
    let login = GatedLogin(.notRegistered)
    let serial = CaptureLoginItemSerializer(login, deadline: ManualDeadline())
    let bar = BarSwitch(false)
    await bar.holdNextWrite()
    let write = Task { await serial.setCaptureBarEnabled(true, preferences: bar) }
    #expect(await turns { await bar.writeIsHeld() })
    let refresh = Task { await serial.reconcile(barEnabled: false, preferences: bar) }
    #expect(await refresh.value == .notRegistered)
    await bar.releaseWrite()
    await write.value
    #expect(await serial.status() == .notRegistered)
    #expect(await login.mutations == [])
}
