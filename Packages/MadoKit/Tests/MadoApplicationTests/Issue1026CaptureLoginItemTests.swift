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

    init(_ enabled: Bool) { self.enabled = enabled }

    func isCaptureBarEnabled() async -> Bool {
        let value = enabled
        if holdRead {
            holdRead = false
            await withCheckedContinuation { heldRead = $0 }
        }
        return value
    }
    func setCaptureBarEnabled(_ value: Bool) { enabled = value }
    func holdNextRead() { holdRead = true }
    func readIsHeld() -> Bool { heldRead != nil }
    func releaseRead() {
        heldRead?.resume()
        heldRead = nil
    }
}

/// A login item whose named calls stay open until `release(_:)`, as an `SMAppService` call that does not return would.
/// `mutations` records each register/unregister when it starts.
private actor GatedLogin: CaptureLoginItemPort {
    private(set) var current: CaptureLoginItemStatus
    private(set) var mutations: [String] = []
    private var holds: Set<String>
    private var held: [String: CheckedContinuation<Void, Never>] = [:]

    init(_ status: CaptureLoginItemStatus, hold: Set<String> = []) {
        current = status
        holds = hold
    }
    func status() -> CaptureLoginItemStatus { current }
    func register() async {
        mutations.append("register")
        await pause("register")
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
