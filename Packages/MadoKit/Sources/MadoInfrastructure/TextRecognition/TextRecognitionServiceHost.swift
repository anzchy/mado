import Foundation
import MadoApplication

/// The service side (#1107, ADR-0024). The process stays alive and serves requests one after another or at once, so a
/// second recognition does not wait for launchd's relaunch limit. A process whose recogniser failed with
/// `.recognitionFailed` takes no more requests: `begin` answers token 0, and the process ends once its running requests
/// have answered. It also ends by itself after `idleLimit` without a request; a `begin` that arrives while it ends gets
/// token 0, so the client goes to a new process. Recognition runs off the connection's queue.
public final class TextRecognitionServiceHost: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public typealias Recognise = @Sendable (Data) async throws(TextRecognitionError) -> [TextRecognitionLine]
    public typealias Schedule = @Sendable (Duration, @escaping @Sendable () -> Void) -> Void

    private let processID: Int32
    private let recogniseImage: Recognise
    private let idleLimit: Duration
    private let exitGrace: Duration
    private let schedule: Schedule
    private let exitProcess: @Sendable () -> Void

    private let lock = NSLock()
    private var nextToken: UInt64 = 1
    /// Taken requests whose image has not arrived, by the connection that took them.
    private var taken: [UInt64: ObjectIdentifier] = [:]
    /// Started work is keyed by token so cancelling one request cannot affect another.
    private var running: [UInt64: (owner: ObjectIdentifier, task: Task<Void, Never>)] = [:]
    private var recogniserFailed = false
    private var ending = false
    private var idleRound: UInt64 = 0

    public init(processID: Int32, recognise: @escaping Recognise, idleLimit: Duration = .seconds(60),
                exitGrace: Duration = .seconds(1), schedule: @escaping Schedule = TextRecognitionServiceHost.later,
                exit: @escaping @Sendable () -> Void) {
        self.processID = processID
        self.recogniseImage = recognise
        self.idleLimit = idleLimit
        self.exitGrace = exitGrace
        self.schedule = schedule
        self.exitProcess = exit
        super.init()
        lock.lock()
        let round = startIdleRound()
        lock.unlock()
        scheduleIdleEnd(round)
    }

    /// Runs `action` after `delay`.
    public static let later: Schedule = { delay, action in
        Task.detached { try? await Task.sleep(for: delay); action() }
    }

    /// The service executable's host: the real on-device recogniser and this process. `failingImage`
    /// exists for Debug test builds only (the service's main passes it under `#if DEBUG`): that exact image fails as a
    /// purged recogniser would.
    public static func bundled(failingImage: Data? = nil, exit: @escaping @Sendable () -> Void) -> TextRecognitionServiceHost {
        let provider = OnDeviceTextRecognitionProvider()
        return TextRecognitionServiceHost(processID: getpid(), recognise: { image throws(TextRecognitionError) in
            if let failingImage, image == failingImage {
                throw .recognitionFailed(domain: "io.github.anzchy.mado.test", code: 1107)
            }
            return try await provider.recogniseLines(image, priority: .userInitiated)
        }, exit: exit)
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = makeSession()
        connection.exportedInterface = TextRecognitionServiceInterface.make()
        connection.exportedObject = session
        connection.invalidationHandler = { session.connectionEnded() }
        connection.interruptionHandler = { session.connectionEnded() }
        connection.resume()
        return true
    }

    /// One connection's exported object.
    func makeSession() -> Session { Session(host: self) }

    fileprivate func take(for session: Session) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        guard !recogniserFailed, !ending else { return 0 }
        let token = nextToken
        nextToken &+= 1
        if nextToken == 0 { nextToken = 1 }
        taken[token] = ObjectIdentifier(session)
        idleRound &+= 1
        return token
    }

    fileprivate func recognise(_ token: UInt64, for session: Session, image: Data,
                               reply: @escaping @Sendable (Data) -> Void) {
        lock.lock()
        guard token != 0, !recogniserFailed, !ending, taken[token] == ObjectIdentifier(session) else {
            lock.unlock()
            reply(TextRecognitionServiceReply.rejected.encoded())
            return
        }
        taken[token] = nil
        let recogniseImage = recogniseImage
        let task = Task.detached(priority: .userInitiated) { [self] in
            var failedHere = false
            let result: Data
            do throws(TextRecognitionError) {
                result = TextRecognitionServiceReply.lines(try await recogniseImage(image)).encoded()
            } catch {
                if case .recognitionFailed = error { failedHere = true }
                result = TextRecognitionServiceReply.failed(error).encoded()
            }
            // The failure closes admission under the same lock as begin and recognise, before publishing the reply.
            if finished(token, failedHere: failedHere) { reply(result) }
        }
        running[token] = (ObjectIdentifier(session), task)
        lock.unlock()
    }

    private func finished(_ token: UInt64, failedHere: Bool) -> Bool {
        lock.lock()
        if failedHere { recogniserFailed = true; taken.removeAll() }
        guard running.removeValue(forKey: token) != nil else {
            if failedHere { quieted() } else { lock.unlock() }
            return false
        }
        quieted()
        return true
    }

    fileprivate func cancel(_ token: UInt64, for session: Session) {
        lock.lock()
        let owner = ObjectIdentifier(session)
        if taken[token] == owner { taken[token] = nil; quieted(); return }
        guard let work = running[token], work.owner == owner else { lock.unlock(); return }
        running[token] = nil
        quieted()
        work.task.cancel()
    }

    fileprivate func ended(_ session: Session) {
        lock.lock()
        let id = ObjectIdentifier(session)
        let before = taken.count
        taken = taken.filter { $0.value != id }
        let cancelled = running.filter { $0.value.owner == id }.map(\.value.task)
        running = running.filter { $0.value.owner != id }
        if taken.count == before && cancelled.isEmpty { lock.unlock(); return }
        quieted()
        for task in cancelled { task.cancel() }
    }

    /// Called with the lock held; releases it. When no request is taken or running, a process whose recogniser failed
    /// ends after `exitGrace` (its last answer has time to leave), any other after `idleLimit`.
    private func quieted() {
        guard taken.isEmpty, running.isEmpty, !ending else { lock.unlock(); return }
        if recogniserFailed {
            lock.unlock()
            schedule(exitGrace) { [self] in endIfQuiet(round: nil) }
        } else {
            let round = startIdleRound()
            lock.unlock()
            scheduleIdleEnd(round)
        }
    }

    private func startIdleRound() -> UInt64 {
        idleRound &+= 1
        return idleRound
    }

    private func scheduleIdleEnd(_ round: UInt64) {
        schedule(idleLimit) { [self] in endIfQuiet(round: round) }
    }

    /// Ends the process once. An idle end counts only if no request came since `round` was started.
    private func endIfQuiet(round: UInt64?) {
        lock.lock()
        guard !ending, taken.isEmpty, running.isEmpty, round == nil || round == idleRound else { lock.unlock(); return }
        ending = true
        lock.unlock()
        exitProcess()
    }

    final class Session: NSObject, TextRecognitionServiceXPC, @unchecked Sendable {
        private let host: TextRecognitionServiceHost

        init(host: TextRecognitionServiceHost) { self.host = host }

        func begin(reply: @escaping @Sendable (Int32, UInt64) -> Void) {
            reply(host.processID, host.take(for: self))
        }

        func recognise(_ token: UInt64, image: Data, reply: @escaping @Sendable (Data) -> Void) {
            host.recognise(token, for: self, image: image, reply: reply)
        }

        func cancel(_ token: UInt64) { host.cancel(token, for: self) }

        func connectionEnded() { host.ended(self) }
    }
}
