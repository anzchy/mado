import Foundation
import MadoApplication
import MadoInfrastructure

/// The helper's side of 截图并识别表格's hand-off (#878 fix1 WI-2). Stub.
@MainActor final class CaptureTableSender {
    /// Why a request did not reach Mado; the status line says so.
    enum Failure: Equatable { case noContainer, notWritten, madoUnreachable }

    let store: (any CaptureTableHandoffPort)?
    var now: () -> Date = Date.init
    /// Tells a running Mado (the Darwin notification).
    var post: () -> Void = {}
    /// Gets Mado to take the request: launched when it is not running.
    var wake: (CaptureTableRequest.Kind) async throws -> Void
    /// Runs `body` on the main actor after `delay` seconds.
    var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { _, _ in }

    init(store: (any CaptureTableHandoffPort)?, wake: @escaping (CaptureTableRequest.Kind) async throws -> Void) {
        self.store = store
        self.wake = wake
    }

    /// Stub: nothing is sent.
    func send(_ kind: CaptureTableRequest.Kind, image: Data?) async -> Failure? { nil }

    /// Stub: nothing is swept.
    func sweepStale() async {}
}
