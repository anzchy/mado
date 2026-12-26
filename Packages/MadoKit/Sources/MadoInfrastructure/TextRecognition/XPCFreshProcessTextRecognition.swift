import Foundation
import MadoApplication

/// One answer of the service, with the process that gave it.
public struct FreshProcessAnswer: Sendable {
    public let processID: Int32
    public let lines: [TextRecognitionLine]
}

/// The client of the bundled service (#1107, ADR-0024). Requests to one service run one at a time; each waits until
/// the previous request's process has ended, so it reaches a new process (a message sent to a process that is exiting
/// can wait unanswered). launchd starts a service at most once every 10 seconds, so a request right after another can
/// wait that long; the caller's time limit covers it.
public struct XPCFreshProcessTextRecognition: FreshProcessTextRecognising {
    public let serviceName: String
    private let exitWait: Duration

    public init(serviceName: String = TextRecognitionServiceName.bundled, exitWait: Duration = .seconds(5)) {
        self.serviceName = serviceName
        self.exitWait = exitWait
    }

    public func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        try await request(image).lines
    }

    /// Recognises `image` in a new service process. Cancelling ends the request and its process.
    public func request(_ image: Data) async throws(FreshProcessFailure) -> FreshProcessAnswer {
        let gate = FreshProcessGate.shared(for: serviceName)
        guard await gate.acquire() else { throw FreshProcessFailure(stage: .connect, reason: .cancelled) }
        let exchange = FreshProcessExchange()
        let connection = NSXPCConnection(serviceName: serviceName)
        connection.remoteObjectInterface = TextRecognitionServiceInterface.make()
        connection.interruptionHandler = { exchange.handle(.interrupted) }
        connection.invalidationHandler = { exchange.handle(.invalidated) }
        connection.resume()
        let link = ServiceLink(connection: connection, proxy: connection.remoteObjectProxyWithErrorHandler { error in
            exchange.handle((error as NSError).code == NSXPCConnectionInterrupted ? .interrupted : .invalidated)
        } as? TextRecognitionServiceXPC)

        let result = await withTaskCancellationHandler {
            await exchange.awaitOutcome {
                guard let proxy = link.proxy else { return exchange.handle(.invalidated) }
                proxy.begin { processID, accepted in
                    guard accepted else { return exchange.handle(.rejected) }
                    exchange.handle(.accepted(processID))
                    guard exchange.outcome == nil else { return }
                    link.proxy?.recognise(image) { exchange.handle(.reply($0)) }
                }
            }
        } onCancel: {
            exchange.handle(.cancelled)
        }

        // The next request waits until this one's process has ended; the caller does not.
        let exitWait = exitWait
        Task.detached(priority: .utility) {
            if exchange.needsFinish {
                link.proxy?.finish()
                _ = await exchange.waitForProcessEnd(timeout: exitWait)
            }
            link.connection.invalidate()
            gate.release()
        }
        return try result.get()
    }
}

private final class ServiceLink: @unchecked Sendable {
    let connection: NSXPCConnection
    let proxy: (any TextRecognitionServiceXPC)?
    init(connection: NSXPCConnection, proxy: (any TextRecognitionServiceXPC)?) {
        self.connection = connection; self.proxy = proxy
    }
}

/// One request's XPC events, reduced to the first outcome (#1107). Before the service accepts, an ended connection
/// means no process took the request; after, it means the process ended without answering.
final class FreshProcessExchange: @unchecked Sendable {
    enum Event { case accepted(Int32), rejected, reply(Data), interrupted, invalidated, cancelled }

    private let lock = NSLock()
    private var processID: Int32?
    private var result: Result<FreshProcessAnswer, FreshProcessFailure>?
    private var ended = false
    private var waiting: [CheckedContinuation<Result<FreshProcessAnswer, FreshProcessFailure>, Never>] = []
    private var endWaiting: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func handle(_ event: Event) {
        lock.lock()
        var settled: Result<FreshProcessAnswer, FreshProcessFailure>?
        var endedNow: [CheckedContinuation<Bool, Never>] = []
        switch event {
        case .accepted(let id):
            if processID == nil, !ended { processID = id }
        case .rejected:
            settled = .failure(FreshProcessFailure(stage: .connect, reason: .rejected))
        case .reply(let data):
            settled = Self.outcome(of: data, processID: processID ?? 0)
        case .interrupted, .invalidated:
            settled = .failure(processID == nil ? FreshProcessFailure(stage: .connect, reason: .unavailable)
                                                : FreshProcessFailure(stage: .recognise, reason: .interrupted))
            ended = true
            endedNow = Array(endWaiting.values)
            endWaiting = [:]
        case .cancelled:
            settled = .failure(FreshProcessFailure(stage: processID == nil ? .connect : .recognise, reason: .cancelled))
        }
        var resumed: [CheckedContinuation<Result<FreshProcessAnswer, FreshProcessFailure>, Never>] = []
        if let settled, result == nil {
            result = settled
            resumed = waiting
            waiting = []
        }
        let final = result
        lock.unlock()
        for continuation in endedNow { continuation.resume(returning: true) }
        if let final { for continuation in resumed { continuation.resume(returning: final) } }
    }

    var outcome: Result<FreshProcessAnswer, FreshProcessFailure>? {
        lock.lock(); defer { lock.unlock() }
        return result
    }

    /// Calls `start` (unless the outcome is already known) and waits for the outcome.
    func awaitOutcome(start: () -> Void) async -> Result<FreshProcessAnswer, FreshProcessFailure> {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            waiting.append(continuation)
            lock.unlock()
            start()
        }
    }

    /// The service took the request and its process has not been seen to end.
    var needsFinish: Bool {
        lock.lock(); defer { lock.unlock() }
        return processID != nil && !ended
    }

    /// True when the process ended within `timeout`.
    func waitForProcessEnd(timeout: Duration) async -> Bool {
        let id = UUID()
        return await withCheckedContinuation { continuation in
            lock.lock()
            if ended {
                lock.unlock()
                continuation.resume(returning: true)
                return
            }
            endWaiting[id] = continuation
            lock.unlock()
            Task.detached { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.giveUpWaiting(id)
            }
        }
    }

    private func giveUpWaiting(_ id: UUID) {
        lock.lock()
        let continuation = endWaiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(returning: false)
    }

    private static func outcome(of data: Data, processID: Int32) -> Result<FreshProcessAnswer, FreshProcessFailure> {
        switch TextRecognitionServiceReply.decode(data) {
        case .lines(let lines)?: .success(FreshProcessAnswer(processID: processID, lines: lines))
        case .rejected?: .failure(FreshProcessFailure(stage: .connect, reason: .rejected))
        case .failed(let error)?: .failure(FreshProcessFailure(stage: .recognise, reason: reason(of: error)))
        case nil: .failure(FreshProcessFailure(stage: .reply, reason: .undecodable))
        }
    }
}

private func reason(of error: TextRecognitionError) -> FreshProcessReason {
    switch error {
    case .invalidImage: .invalidImage
    case .cancelled: .cancelled
    case .recognitionFailed(let domain, let code): .recognitionFailed(domain: domain, code: code)
    default: .recognitionFailed(domain: "TextRecognitionError", code: -1)
    }
}

/// Runs one request at a time per service.
final class FreshProcessGate: @unchecked Sendable {
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: FreshProcessGate] = [:]

    static func shared(for serviceName: String) -> FreshProcessGate {
        registryLock.lock(); defer { registryLock.unlock() }
        if let gate = registry[serviceName] { return gate }
        let gate = FreshProcessGate()
        registry[serviceName] = gate
        return gate
    }

    private let lock = NSLock()
    private var busy = false
    private var queue: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    /// False when cancelled while waiting; the gate is not taken then.
    func acquire() async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: false)
                } else if !busy {
                    busy = true
                    lock.unlock()
                    continuation.resume(returning: true)
                } else {
                    queue.append((id, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            let index = queue.firstIndex { $0.id == id }
            let waiter = index.map { queue.remove(at: $0).continuation }
            lock.unlock()
            waiter?.resume(returning: false)
        }
    }

    func release() {
        lock.lock()
        if queue.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = queue.removeFirst().continuation
            lock.unlock()
            next.resume(returning: true)
        }
    }
}
