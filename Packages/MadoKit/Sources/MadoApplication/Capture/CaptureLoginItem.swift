import Foundation
import os

/// `SMAppService.Status` for the helper's login item, without importing ServiceManagement here.
public enum CaptureLoginItemStatus: Equatable, Sendable {
    case enabled, notRegistered, requiresApproval, notFound
}

/// Start at login for the capture helper (#685, ADR-0018: an `SMAppService` login item).
public protocol CaptureLoginItemPort: Sendable {
    func status() async -> CaptureLoginItemStatus
    func register() async throws
    func unregister() async throws
    /// `SMAppService.openSystemSettingsLoginItems()`, the only System Settings link on the tab.
    func openLoginItemsSettings() async
    /// #1021: the status after removing an item left with the bar off. `barEnabled` is the switch the caller read
    /// once for this refresh; the switch is read again right before any removal.
    func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus
    /// #1026: writes the bar switch. A serialiser orders the write with its removals; anything else writes it directly.
    func setCaptureBarEnabled(_ enabled: Bool, preferences: any CaptureBarPreferencePort) async
}

public extension CaptureLoginItemPort {
    func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        await CaptureLoginReconciliation.reconcile(loginItem: self, barEnabled: barEnabled, preferences: preferences)
    }

    func setCaptureBarEnabled(_ enabled: Bool, preferences: any CaptureBarPreferencePort) async {
        await preferences.setCaptureBarEnabled(enabled)
    }
}

/// #1026: a login-item call that did not finish within its bound. Callers surface it like any other refusal.
public enum CaptureLoginItemError: Error, Equatable, Sendable {
    case timedOut
}

/// #1026: how long one login-item call may wait, queued or in progress, before its caller gets a refusal.
public protocol CaptureLoginDeadline: Sendable {
    /// Returns once the bound has passed; throws when the waiting task is cancelled first.
    func elapse() async throws
}

/// The default bound: a few seconds on the continuous clock.
public struct CaptureLoginSleepDeadline: CaptureLoginDeadline {
    public let bound: Duration

    public init(_ bound: Duration = .seconds(10)) { self.bound = bound }

    public func elapse() async throws { try await Task.sleep(for: bound) }
}

/// What the 「登录时启动」 row shows. The switch reflects the system's status, not a stored flag; it is greyed while
/// the bar is off (grilling 5.2).
public struct CaptureLoginPresentation: Equatable, Sendable {
    public let isOn: Bool
    public let isEditable: Bool
    public let needsApproval: Bool
    public let removalFailed: Bool

    public init(isOn: Bool, isEditable: Bool, needsApproval: Bool, removalFailed: Bool = false) {
        self.isOn = isOn
        self.isEditable = isEditable
        self.needsApproval = needsApproval
        self.removalFailed = removalFailed
    }

    /// `.notFound` is what a helper that was never registered reads on a signed build, so it is shown like
    /// `.notRegistered`: off, and editable while the bar is on; turning it on registers (#685 fix r2).
    /// `removalFailed`: the bar is off but the item is still registered (turning the bar off could not remove it),
    /// so the helper may still start at login. Settings says so and offers a retry (#685 fix r1).
    public static func make(status: CaptureLoginItemStatus, barEnabled: Bool) -> CaptureLoginPresentation {
        let registered = status == .enabled || status == .requiresApproval
        return CaptureLoginPresentation(isOn: registered,
                                        isEditable: barEnabled,
                                        needsApproval: barEnabled && status == .requiresApproval,
                                        removalFailed: !barEnabled && registered)
    }
}

/// #1021: the shared switch is the truth for start at login. Only Mado can remove the login item (the helper's own
/// `SMAppService.loginItem(identifier:)` resolves against the helper's bundle and fails with error 22), so Mado removes
/// one left behind with the switch off, on launch and whenever Settings reads the row.
public enum CaptureLoginReconciliation {
    /// The login item's status after reconciling: with the bar off and the item still registered, asks for its removal
    /// once and reads the status again. Nothing registered, or the bar on: no removal is asked for.
    public static func reconcile(loginItem: any CaptureLoginItemPort,
                                 preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        let status = await loginItem.status()
        guard status == .enabled || status == .requiresApproval,
              await preferences.isCaptureBarEnabled() == false else { return status }
        // A refusal is not thrown: the status read again shows Settings' removal-failed row and its Retry.
        do { try await loginItem.unregister() } catch {}
        return await loginItem.status()
    }

    /// #1021 fix1 (L4): `barEnabled` is the switch the caller read once for this refresh, so the row pairs that value
    /// with the status returned here. Read on: nothing is removed. Read off: the switch and the status are read again
    /// right before the removal, so a bar turned back on in the meantime keeps its login item.
    public static func reconcile(loginItem: any CaptureLoginItemPort, barEnabled: Bool,
                                 preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        guard !barEnabled else { return await loginItem.status() }
        return await reconcile(loginItem: loginItem, preferences: preferences)
    }
}

/// #1021 fix1 (M2): one login item for every Mado path that changes it (Settings' refreshes, its switch and Retry,
/// CaptureBarControl's bar-off and launch paths). Calls run one at a time in the order they arrive; a removal asked
/// for while another is already waiting joins that one, and each removal checks the switch and the status itself
/// when its turn comes, so an older removal never undoes a newer enable.
///
/// #1026: every call waits at most its bound (`deadline`), queued or in progress. Past it the caller gets a refusal
/// (`CaptureLoginItemError.timedOut`; a status read or a reconcile reads the system's status instead) while the
/// system call, which cannot be cancelled, keeps the queue until it returns, so two calls never overlap. A call whose
/// caller is gone (cancelled or refused) before its turn never runs; a removal runs only while one of its waiters is
/// still there. The bar switch write goes through `setCaptureBarEnabled(_:preferences:)`: a bar-on write overlapping a
/// removal makes that removal register the item again when the switch still reads on afterwards.
public actor CaptureLoginItemSerializer: CaptureLoginItemPort {
    private enum Call: Sendable {
        case status, register, unregister
        case removal(any CaptureBarPreferencePort)
    }

    private struct Entry: Sendable {
        let id: Int
        let call: Call
        var gates: [CallGate]
        var isLive: Bool { gates.contains { !$0.isSettled } }
    }

    private let base: any CaptureLoginItemPort
    private let deadline: any CaptureLoginDeadline
    private var busy = false
    private var queue: [Entry] = []
    private var lastID = 0
    private var waitingRemoval: Int?
    private var barOnWritesInFlight = 0
    private var barOnWriteMark = 0
    private let log: @Sendable (String) -> Void

    /// `log` (test seam): where a refused call that finished later is reported.
    public init(_ base: any CaptureLoginItemPort, deadline: any CaptureLoginDeadline = CaptureLoginSleepDeadline(),
                log: @escaping @Sendable (String) -> Void = CaptureLoginItemSerializer.systemLog) {
        self.base = base
        self.deadline = deadline
        self.log = log
    }

    /// The capture log the login-item adapter also writes to.
    public static let systemLog: @Sendable (String) -> Void = { line in
        Logger(subsystem: "io.github.anzchy.mado", category: "capture").notice("\(line, privacy: .public)")
    }

    /// Test seam: calls waiting behind the one in progress (a removal and the refreshes that joined it count once;
    /// calls whose callers are gone do not count).
    func pendingWaiters() -> Int { queue.filter(\.isLive).count }

    /// Test seam: callers still waiting on queued calls (each joiner of a removal counts).
    func pendingCallers() -> Int { queue.reduce(0) { $0 + $1.gates.filter { !$0.isSettled }.count } }

    public func status() async -> CaptureLoginItemStatus {
        if case .done(.success(.status(let status))) = await submit(.status) { return status }
        return await base.status()
    }

    public func register() async throws { try await mutate(.register) }

    public func unregister() async throws { try await mutate(.unregister) }

    public func openLoginItemsSettings() async { await base.openLoginItemsSettings() }

    public func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        guard !barEnabled else { return await status() }
        if case .done(.success(.status(let status))) = await submit(.removal(preferences)) { return status }
        // Refused or cancelled: the status as the system reports it now, which shows a removal not done.
        return await base.status()
    }

    /// Not queued, so a removal that does not return cannot hold up the switch.
    public func setCaptureBarEnabled(_ enabled: Bool, preferences: any CaptureBarPreferencePort) async {
        guard enabled else { return await preferences.setCaptureBarEnabled(false) }
        barOnWritesInFlight += 1
        barOnWriteMark &+= 1
        await preferences.setCaptureBarEnabled(true)
        barOnWritesInFlight -= 1
        barOnWriteMark &+= 1
    }

    private func mutate(_ call: Call) async throws {
        switch await submit(call) {
        case .done(let result): _ = try result.get()
        case .timedOut: throw CaptureLoginItemError.timedOut
        case .cancelled: throw CancellationError()
        }
    }

    /// Queues `call` (or joins the removal already waiting) and waits for its outcome, its bound or its cancellation,
    /// whichever comes first.
    private func submit(_ call: Call) async -> CallGate.Outcome {
        if Task.isCancelled { return .cancelled }
        let gate = CallGate()
        if case .removal = call, let id = waitingRemoval,
           let index = queue.firstIndex(where: { $0.id == id }), queue[index].isLive {
            queue[index].gates.append(gate)
        } else {
            lastID += 1
            queue.append(Entry(id: lastID, call: call, gates: [gate]))
            if case .removal = call { waitingRemoval = lastID }
            startNext()
        }
        let timer = Task { [deadline] in
            do { try await deadline.elapse() } catch { return }
            gate.settle(.timedOut)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await gate.wait()
        } onCancel: {
            gate.settle(.cancelled)
        }
    }

    /// Starts the first call whose caller is still waiting. It runs in its own task so a caller past its bound can
    /// return while the system call goes on; that task exists only while the call runs.
    private func startNext() {
        guard !busy else { return }
        while !queue.isEmpty {
            let entry = queue.removeFirst()
            // Its turn has come: a later request waits for a fresh check rather than joining this one.
            if entry.id == waitingRemoval { waitingRemoval = nil }
            guard entry.isLive else { continue }
            busy = true
            Task { await self.run(entry) }
            return
        }
    }

    private func run(_ entry: Entry) async {
        defer {
            busy = false
            startNext()
        }
        guard entry.isLive else { return }
        let result: Result<CallGate.Payload, any Error>
        switch entry.call {
        case .status:
            result = .success(.status(await base.status()))
        case .register:
            do { try await base.register(); result = .success(.finished) } catch { result = .failure(error) }
        case .unregister:
            do { try await base.unregister(); result = .success(.finished) } catch { result = .failure(error) }
        case .removal(let preferences):
            result = .success(.status(await removeLeftItem(preferences)))
        }
        for gate in entry.gates { gate.settle(.done(result)) }
    }

    /// `CaptureLoginReconciliation.reconcile(loginItem:preferences:)` on the base, plus #1026 item 3: a bar-on write
    /// that overlapped the switch check or the removal, and still holds afterwards, gets its login item back.
    private func removeLeftItem(_ preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        let status = await base.status()
        guard status == .enabled || status == .requiresApproval else { return status }
        let mark = barOnWriteMark
        let writingAtCheck = barOnWritesInFlight > 0
        guard await preferences.isCaptureBarEnabled() == false else { return status }
        // A refusal is not thrown: the status read again shows Settings' removal-failed row and its Retry.
        do { try await base.unregister() } catch { return await base.status() }
        let barOnOverlapped = writingAtCheck || barOnWriteMark != mark || barOnWritesInFlight > 0
        if barOnOverlapped, await preferences.isCaptureBarEnabled() {
            try? await base.register()
        }
        return await base.status()
    }
}

/// One caller's outcome: the first of the call's result, its bound and its cancellation settles it.
private final class CallGate: @unchecked Sendable {
    enum Payload: Sendable {
        case finished
        case status(CaptureLoginItemStatus)
    }

    enum Outcome: Sendable {
        case done(Result<Payload, any Error>)
        case timedOut
        case cancelled
    }

    private let lock = NSLock()
    private var outcome: Outcome?
    private var waiter: CheckedContinuation<Outcome, Never>?

    var isSettled: Bool { lock.withLock { outcome != nil } }

    func settle(_ value: Outcome) {
        let waiter: CheckedContinuation<Outcome, Never>? = lock.withLock {
            guard outcome == nil else { return nil }
            outcome = value
            defer { self.waiter = nil }
            return self.waiter
        }
        waiter?.resume(returning: value)
    }

    func wait() async -> Outcome {
        await withCheckedContinuation { continuation in
            let ready: Outcome? = lock.withLock {
                if let outcome { return outcome }
                waiter = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}
