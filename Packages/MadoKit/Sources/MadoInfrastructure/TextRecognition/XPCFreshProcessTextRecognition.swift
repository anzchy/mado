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

/// The client of the bundled service (#1107, ADR-0024). Requests share one live service process, one after another or
/// at once. When the recogniser fails in that process, the process is not used again: the client waits for it to end
/// and makes one more attempt in a new process; a second failure is reported. Only a crash-free `.recognitionFailed`
/// is tried again; an invalid image, a cancel or a crash is reported at once. A process that refuses (it failed or is
/// ending) or does not answer `begin` within `beginWait` is left for a new connection, up to three times.
public struct XPCFreshProcessTextRecognition: FreshProcessTextRecognising {
    public let serviceName: String
    private let connections: ServiceConnections
    private let beginWait: Duration
    private let endWait: Duration
    private let onAttempt: (@Sendable (FreshProcessAttempt) -> Void)?

    /// `beginWait` covers launchd's relaunch limit (one start per 10 seconds); the caller's time limit covers the whole.
    public init(serviceName: String = TextRecognitionServiceName.bundled, beginWait: Duration = .seconds(12),
                endWait: Duration = .seconds(12), onAttempt: (@Sendable (FreshProcessAttempt) -> Void)? = nil) {
        self.init(serviceName: serviceName, connections: .shared(for: serviceName), beginWait: beginWait,
                  endWait: endWait, onAttempt: onAttempt)
    }

    init(connections: ServiceConnections, beginWait: Duration, endWait: Duration,
         onAttempt: @escaping @Sendable (FreshProcessAttempt) -> Void) {
        self.init(serviceName: "", connections: connections, beginWait: beginWait, endWait: endWait, onAttempt: onAttempt)
    }

    private init(serviceName: String, connections: ServiceConnections, beginWait: Duration, endWait: Duration,
                 onAttempt: (@Sendable (FreshProcessAttempt) -> Void)?) {
        self.serviceName = serviceName
        self.connections = connections
        self.beginWait = beginWait
        self.endWait = endWait
        self.onAttempt = onAttempt
    }

    public func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        try await request(image).lines
    }

    /// Recognises `image` in the service. Cancelling ends this request only.
    public func request(_ image: Data) async throws(FreshProcessFailure) -> FreshProcessAnswer {
        var connectsLeft = 3
        var triedAgain = false
        while connectsLeft > 0 {
            if Task.isCancelled { throw FreshProcessFailure(stage: .connect, reason: .cancelled) }
            let line = connections.current()
            switch await line.attempt(image, beginWait: beginWait) {
            case .answered(let answer):
                onAttempt?(FreshProcessAttempt(processID: answer.processID, failure: nil))
                return answer
            case .failed(let processID, let failure):
                if let processID { onAttempt?(FreshProcessAttempt(processID: processID, failure: failure)) }
                guard case .recognitionFailed = failure.reason, processID != nil, !triedAgain else { throw failure }
                triedAgain = true
                await line.waitForEnd(timeout: endWait)
                connections.retire(line)
                continue
            case .refused:
                await line.waitForEnd(timeout: endWait)
                connections.retire(line)
            case .lost:
                connections.retire(line)
            }
            connectsLeft -= 1
        }
        throw FreshProcessFailure(stage: .connect, reason: .unavailable)
    }
}

/// The connections to one service: one current connection that requests share, replaced when its process ends,
/// refuses, or fails.
final class ServiceConnections: @unchecked Sendable {
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: ServiceConnections] = [:]

    static func shared(for serviceName: String) -> ServiceConnections {
        registryLock.lock(); defer { registryLock.unlock() }
        if let connections = registry[serviceName] { return connections }
        let connections = ServiceConnections { NSXPCConnection(serviceName: serviceName) }
        registry[serviceName] = connections
        return connections
    }

    private let connect: @Sendable () -> NSXPCConnection
    private let lock = NSLock()
    private var line: ServiceLine?

    init(connect: @escaping @Sendable () -> NSXPCConnection) { self.connect = connect }

    func current() -> ServiceLine {
        lock.lock()
        if let line, line.usable { lock.unlock(); return line }
        let old = line
        let fresh = ServiceLine(connect())
        line = fresh
        lock.unlock()
        old?.retire()
        return fresh
    }

    /// No new request goes to `line`; it closes when its running requests are done.
    func retire(_ retired: ServiceLine) {
        lock.lock()
        if line === retired { line = nil }
        lock.unlock()
        retired.retire()
    }
}

/// One connection to one service process.
final class ServiceLine: @unchecked Sendable {
    private let connection: NSXPCConnection
    private let lock = NSLock()
    private var ended = false
    private var retired = false
    private var closed = false
    private var inFlight = 0
    private var exchanges: [ObjectIdentifier: FreshProcessExchange] = [:]
    private var endWaiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    var endWaiterCount: Int {
        lock.lock(); defer { lock.unlock() }
        return endWaiting.count
    }

    init(_ connection: NSXPCConnection) {
        self.connection = connection
        connection.remoteObjectInterface = TextRecognitionServiceInterface.make()
        connection.interruptionHandler = { [weak self] in self?.didEnd() }
        connection.invalidationHandler = { [weak self] in self?.didEnd() }
        connection.resume()
    }

    var usable: Bool {
        lock.lock(); defer { lock.unlock() }
        return !ended && !retired
    }

    func attempt(_ image: Data, beginWait: Duration) async -> AttemptResult {
        let exchange = FreshProcessExchange(), key = ObjectIdentifier(exchange)
        guard enter(exchange, key) else { return .lost }

        let proxy = ServiceProxy(connection.remoteObjectProxyWithErrorHandler { _ in exchange.handle(.ended) }
            as? TextRecognitionServiceXPC)
        let limit = Task.detached {
            try? await Task.sleep(for: beginWait)
            if !Task.isCancelled { exchange.handle(.beginTimedOut) }
        }
        let result = await withTaskCancellationHandler {
            await exchange.awaitOutcome {
                guard let service = proxy.service else { return exchange.handle(.ended) }
                service.begin { processID, token in
                    guard token != 0 else { return exchange.handle(.refused) }
                    guard exchange.claim(processID, cancel: { proxy.service?.cancel(token) }) else {
                        proxy.service?.cancel(token)
                        return
                    }
                    // A cancellation settled before begin answered never sends the image.
                    exchange.sendImageUnlessCancelled(token: token, image: image, service: proxy.service) {
                        exchange.handle(.reply($0))
                    }
                }
            }
        } onCancel: {
            exchange.handle(.cancelled)
        }
        limit.cancel()
        leave(key)
        return result
    }

    private func enter(_ exchange: FreshProcessExchange, _ key: ObjectIdentifier) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return false }
        inFlight += 1
        exchanges[key] = exchange
        return true
    }

    private func leave(_ key: ObjectIdentifier) {
        lock.lock()
        inFlight -= 1
        exchanges[key] = nil
        let close = takeClose()
        lock.unlock()
        if close { connection.invalidate() }
    }

    /// Registers `continuation` unless the process has already ended; false means resume it now.
    private func addEndWaiter(_ id: UUID, _ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !ended, !Task.isCancelled else { return false }
        endWaiting[id] = continuation
        return true
    }

    /// Returns when the process has ended, after `timeout`, or when cancelled.
    func waitForEnd(timeout: Duration) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard addEndWaiter(id, continuation) else { return continuation.resume() }
                Task.detached { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.stopWaiting(id)
                }
            }
        } onCancel: {
            stopWaiting(id)
        }
    }

    func retire() {
        lock.lock()
        retired = true
        let close = takeClose()
        lock.unlock()
        if close { connection.invalidate() }
    }

    /// With the lock held: true once, when a retired line has nothing in flight.
    private func takeClose() -> Bool {
        guard retired, inFlight == 0, !closed else { return false }
        closed = true
        return true
    }

    private func stopWaiting(_ id: UUID) {
        lock.lock()
        let continuation = endWaiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume()
    }

    private func didEnd() {
        lock.lock()
        ended = true
        let running = Array(exchanges.values)
        let waiting = Array(endWaiting.values)
        endWaiting = [:]
        lock.unlock()
        for exchange in running { exchange.handle(.ended) }
        for continuation in waiting { continuation.resume() }
    }
}

/// The service's proxy, handed to XPC reply blocks.
private final class ServiceProxy: @unchecked Sendable {
    let service: (any TextRecognitionServiceXPC)?
    init(_ service: (any TextRecognitionServiceXPC)?) { self.service = service }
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

/// One attempt's XPC events, reduced to the first outcome (#1107). Before the process takes the request, an ended
/// connection or a late `begin` means another process should take it; after, it means the process ended unanswered.
final class FreshProcessExchange: @unchecked Sendable {
    enum Event { case accepted(Int32), refused, reply(Data), ended, beginTimedOut, cancelled }

    private let lock = NSLock()
    private var processID: Int32?
    private var result: AttemptResult?
    private var cancelTaken: (@Sendable () -> Void)?
    private var waiting: [CheckedContinuation<AttemptResult, Never>] = []

    func handle(_ event: Event) {
        lock.lock()
        var settled: AttemptResult?
        var cancel: (@Sendable () -> Void)?
        switch event {
        case .accepted(let id):
            if processID == nil, result == nil { processID = id }
        case .refused:
            settled = .refused
        case .reply(let data):
            settled = Self.outcome(of: data, processID: processID ?? 0)
        case .ended:
            settled = processID.map { .failed($0, FreshProcessFailure(stage: .recognise, reason: .interrupted)) } ?? .lost
        case .beginTimedOut:
            if processID == nil { settled = .lost }
        case .cancelled:
            settled = .failed(processID, FreshProcessFailure(stage: processID == nil ? .connect : .recognise,
                                                             reason: .cancelled))
            if result == nil { cancel = cancelTaken }
        }
        var resumed: [CheckedContinuation<AttemptResult, Never>] = []
        if let settled, result == nil {
            result = settled
            resumed = waiting
            waiting = []
        }
        let final = result
        lock.unlock()
        cancel?()
        if let final { for continuation in resumed { continuation.resume(returning: final) } }
    }

    /// Registers the token only while this exchange is live. A late begin must release its token without an image.
    func claim(_ id: Int32, cancel: @escaping @Sendable () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard result == nil else { return false }
        processID = id
        cancelTaken = cancel
        return true
    }

    var outcome: AttemptResult? {
        lock.lock(); defer { lock.unlock() }
        return result
    }

    /// A cancellation settled after `claim` but before the image send releases the token instead.
    func sendImageUnlessCancelled(token: UInt64, image: Data, service: (any TextRecognitionServiceXPC)?,
                                  reply: @escaping @Sendable (Data) -> Void) {
        let cancelled: Bool
        lock.lock()
        if case .failed(_, let failure)? = result, failure.reason == .cancelled { cancelled = true }
        else { cancelled = false }
        lock.unlock()
        if cancelled { service?.cancel(token) }
        else { service?.recognise(token, image: image, reply: reply) }
    }

    /// Calls `start` (unless the outcome is already known) and waits for the outcome.
    func awaitOutcome(start: () -> Void) async -> AttemptResult {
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

    private static func outcome(of data: Data, processID: Int32) -> AttemptResult {
        switch TextRecognitionServiceReply.decode(data) {
        case .lines(let lines)?: .answered(FreshProcessAnswer(processID: processID, lines: lines))
        case .rejected?: .refused
        case .failed(let error)?: .failed(processID, FreshProcessFailure(stage: .recognise, reason: reason(of: error)))
        case nil: .failed(processID, FreshProcessFailure(stage: .reply, reason: .undecodable))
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
