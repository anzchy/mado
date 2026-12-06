import MadoApplication
import ServiceManagement

/// Start at login for the embedded capture helper (#685, ADR-0018): an `SMAppService` login item, so turning it on
/// never keeps the viewer itself running.
struct SMAppServiceCaptureLoginItem: CaptureLoginItemPort {
    private var service: SMAppService { .loginItem(identifier: CaptureBarIdentity.bundleID) }
    private let unregisterService: @Sendable () async throws -> Void
    private let log: @Sendable (String) -> Void

    /// Test seam (#1021 fix1): the removal call and the log line. Stub: `log` is not used yet.
    init(unregisterService: (@Sendable () async throws -> Void)? = nil,
         log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.unregisterService = unregisterService ?? {
            try await SMAppService.loginItem(identifier: CaptureBarIdentity.bundleID).unregister()
        }
        self.log = log
    }

    func status() async -> CaptureLoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        default: .notRegistered
        }
    }

    func register() async throws { try service.register() }

    func unregister() async throws { try await unregisterService() }

    func openLoginItemsSettings() async { SMAppService.openSystemSettingsLoginItems() }
}
