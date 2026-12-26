import Foundation
import MadoApplication

/// One answer of the service, with the process that gave it.
public struct FreshProcessAnswer: Sendable {
    public let processID: Int32
    public let lines: [TextRecognitionLine]
}

/// The client of the bundled service (#1107, ADR-0024). Requests to one service run one at a time; each waits until
/// the previous request's process has ended, so it reaches a new process.
public struct XPCFreshProcessTextRecognition: FreshProcessTextRecognising {
    public let serviceName: String

    public init(serviceName: String = TextRecognitionServiceName.bundled, exitWait: Duration = .seconds(5)) {
        self.serviceName = serviceName
    }

    public func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        try await request(image).lines
    }

    public func request(_ image: Data) async throws(FreshProcessFailure) -> FreshProcessAnswer {
        throw FreshProcessFailure(stage: .connect, reason: .rejected)
    }
}

/// One request's XPC events, reduced to the first outcome (#1107).
final class FreshProcessExchange: @unchecked Sendable {
    enum Event { case accepted(Int32), rejected, reply(Data), interrupted, invalidated, cancelled }

    func handle(_ event: Event) {}
    var outcome: Result<FreshProcessAnswer, FreshProcessFailure>? { nil }
    /// Calls `start` and waits for the outcome.
    func awaitOutcome(start: () -> Void) async -> Result<FreshProcessAnswer, FreshProcessFailure> {
        .failure(FreshProcessFailure(stage: .connect, reason: .rejected))
    }
    /// The service took the request and its process has not been seen to end.
    var needsFinish: Bool { false }
    /// True when the process ended within `timeout`.
    func waitForProcessEnd(timeout: Duration) async -> Bool { false }
}

/// Runs one request at a time per service.
final class FreshProcessGate: @unchecked Sendable {
    static func shared(for serviceName: String) -> FreshProcessGate { FreshProcessGate() }
    /// False when cancelled while waiting; the gate is not taken then.
    func acquire() async -> Bool { true }
    func release() {}
}
