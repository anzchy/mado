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
}

public extension CaptureLoginItemPort {
    func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        await CaptureLoginReconciliation.reconcile(loginItem: self, barEnabled: barEnabled, preferences: preferences)
    }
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

    /// Stub (#1021 fix1): `barEnabled` is not used yet.
    public static func reconcile(loginItem: any CaptureLoginItemPort, barEnabled: Bool,
                                 preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        await reconcile(loginItem: loginItem, preferences: preferences)
    }
}

/// Stub (#1021 fix1): forwards every call to `base`; serialisation comes with the fix.
public actor CaptureLoginItemSerializer: CaptureLoginItemPort {
    private let base: any CaptureLoginItemPort

    public init(_ base: any CaptureLoginItemPort) { self.base = base }

    /// Test seam: calls waiting behind the one in progress. Stub: nothing waits yet.
    func pendingWaiters() -> Int { 0 }

    public func status() async -> CaptureLoginItemStatus { await base.status() }
    public func register() async throws { try await base.register() }
    public func unregister() async throws { try await base.unregister() }
    public func openLoginItemsSettings() async { await base.openLoginItemsSettings() }
    public func reconcile(barEnabled: Bool, preferences: any CaptureBarPreferencePort) async -> CaptureLoginItemStatus {
        await CaptureLoginReconciliation.reconcile(loginItem: base, barEnabled: barEnabled, preferences: preferences)
    }
}
