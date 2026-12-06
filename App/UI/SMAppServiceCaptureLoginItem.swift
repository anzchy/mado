import MadoApplication
import ServiceManagement
import os

/// Start at login for the embedded capture helper (#685, ADR-0018): an `SMAppService` login item, so turning it on
/// never keeps the viewer itself running.
struct SMAppServiceCaptureLoginItem: CaptureLoginItemPort {
    private var service: SMAppService { .loginItem(identifier: CaptureBarIdentity.bundleID) }
    private let unregisterService: @Sendable () async throws -> Void
    private let log: @Sendable (String) -> Void

    /// Test seam (#1021 fix1): the removal call and the log line.
    init(unregisterService: (@Sendable () async throws -> Void)? = nil,
         log: @escaping @Sendable (String) -> Void = { line in
            Logger(subsystem: "io.github.anzchy.mado", category: "capture").error("\(line, privacy: .public)")
         }) {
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

    /// A refusal leaves one log line with the error's type only: no description, no paths (#1021 fix1 L3). The
    /// caller still decides what to show (Settings' removal-failed row and Retry).
    func unregister() async throws {
        do { try await unregisterService() } catch {
            log("Mado could not remove the capture helper's login item: \(String(describing: type(of: error)))")
            throw error
        }
    }

    func openLoginItemsSettings() async { SMAppService.openSystemSettingsLoginItems() }
}
