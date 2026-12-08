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
public actor CaptureLoginItemSerializer: CaptureLoginItemPort {
    private let base: any CaptureLoginItemPort
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var waitingRemoval: Task<CaptureLoginItemStatus, Never>?
    private let deadline: any CaptureLoginDeadline

    public init(_ base: any CaptureLoginItemPort, deadline: any CaptureLoginDeadline = CaptureLoginSleepDeadline()) {
        self.base = base
        self.deadline = deadline
    }

    /// Test seam: calls waiting behind the one in progress.
    func pendingWaiters() -> Int { waiters.count }

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty { busy = false }
        else { waiters.removeFirst().resume() }
    }

    public func status() async -> CaptureLoginItemStatus {
        await acquire()
        defer { release() }
        return await base.status()
    }

    public func register() async throws {
        await acquire()
        defer { release() }
        try await base.register()
    }

    public func unregister() async throws {
        await acquire()
        defer { release() }
        try await base.unregister()
    }

    public func openLoginItemsSettings() async { await base.openLoginItemsSettings() }

    public func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        guard !barEnabled else { return await status() }
        if let waiting = waitingRemoval { return await waiting.value }
        let removal = Task { await self.removeLeftItem(preferences) }
        waitingRemoval = removal
        return await removal.value
    }

    private func removeLeftItem(_ preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        await acquire()
        // Its turn has come: a later request waits for a fresh check rather than joining this one.
        waitingRemoval = nil
        defer { release() }
        return await CaptureLoginReconciliation.reconcile(loginItem: base, preferences: preferences)
    }
}
