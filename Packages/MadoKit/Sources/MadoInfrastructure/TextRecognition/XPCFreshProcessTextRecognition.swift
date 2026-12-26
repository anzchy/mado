import Foundation
import MadoApplication

/// One answer of the service, with the process that gave it.
public struct FreshProcessAnswer: Sendable {
    public let processID: Int32
    public let lines: [TextRecognitionLine]
}

/// One attempt in a service process: its process ID, and its failure if it gave no text.
public struct FreshProcessAttempt: Sendable, Equatable {
    public let processID: Int32
    public let failure: FreshProcessFailure?
    public init(processID: Int32, failure: FreshProcessFailure?) {
        self.processID = processID; self.failure = failure
    }
}

/// The client of the bundled service (#1107, ADR-0024). Stub (i1107-WI-2b): signatures only.
public struct XPCFreshProcessTextRecognition: FreshProcessTextRecognising {
    public let serviceName: String

    public init(serviceName: String = TextRecognitionServiceName.bundled, beginWait: Duration = .seconds(12),
                endWait: Duration = .seconds(12), onAttempt: @escaping @Sendable (FreshProcessAttempt) -> Void = { _ in }) {
        self.serviceName = serviceName
    }

    init(connections: ServiceConnections, beginWait: Duration, endWait: Duration,
         onAttempt: @escaping @Sendable (FreshProcessAttempt) -> Void) {
        self.serviceName = ""
    }

    public func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        try await request(image).lines
    }

    public func request(_ image: Data) async throws(FreshProcessFailure) -> FreshProcessAnswer {
        throw FreshProcessFailure(stage: .connect, reason: .unavailable)
    }
}

/// The connections to one service. Stub (i1107-WI-2b).
final class ServiceConnections: @unchecked Sendable {
    init(connect: @escaping @Sendable () -> NSXPCConnection) {}
    static func shared(for serviceName: String) -> ServiceConnections {
        ServiceConnections { NSXPCConnection(serviceName: serviceName) }
    }
}

/// One attempt's outcome in one process.
enum AttemptResult: Sendable {
    /// The process takes no more requests.
    case refused
    /// The connection ended, or the process did not answer `begin` in time, before it took the request.
    case lost
    case answered(FreshProcessAnswer)
    case failed(Int32?, FreshProcessFailure)
}

/// One attempt's XPC events, reduced to the first outcome. Stub (i1107-WI-2b).
final class FreshProcessExchange: @unchecked Sendable {
    enum Event { case accepted(Int32), refused, reply(Data), ended, beginTimedOut, cancelled }
    func handle(_ event: Event) {}
    var outcome: AttemptResult? { nil }
    func awaitOutcome(start: () -> Void) async -> AttemptResult { .lost }
}
