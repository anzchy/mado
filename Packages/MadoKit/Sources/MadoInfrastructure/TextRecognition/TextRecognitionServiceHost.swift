import Foundation
import MadoApplication

/// The service side (#1107): one request per process. The first accepted `begin` claims the process; every later
/// `begin` is rejected, so no request ever reaches a process that has recognised before. `finish`, or the end of the
/// claiming connection, ends the process. Recognition runs off the connection's queue, so `finish` is never held up.
public final class TextRecognitionServiceHost: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public typealias Recognise = @Sendable (Data) async throws(TextRecognitionError) -> [TextRecognitionLine]

    private let processID: Int32
    private let recogniseImage: Recognise
    private let exitProcess: @Sendable () -> Void
    private let lock = NSLock()
    private var claimant: ObjectIdentifier?
    private var claimed = false

    public init(processID: Int32, recognise: @escaping Recognise, exit: @escaping @Sendable () -> Void) {
        self.processID = processID
        self.recogniseImage = recognise
        self.exitProcess = exit
    }

    /// The service executable's host: the real on-device recogniser, this process, and `exit(0)`.
    public static func bundled() -> TextRecognitionServiceHost {
        let provider = OnDeviceTextRecognitionProvider()
        return TextRecognitionServiceHost(processID: getpid(), recognise: { image throws(TextRecognitionError) in
            try await provider.recogniseLines(image, priority: .userInitiated)
        }, exit: { exit(0) })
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

    private func claim(_ session: Session) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        claimant = ObjectIdentifier(session)
        return true
    }

    private func owns(_ session: Session) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return claimant == ObjectIdentifier(session)
    }

    final class Session: NSObject, TextRecognitionServiceXPC, @unchecked Sendable {
        private let host: TextRecognitionServiceHost
        private let lock = NSLock()
        private var started = false

        init(host: TextRecognitionServiceHost) { self.host = host }

        func begin(reply: @escaping @Sendable (Int32, Bool) -> Void) {
            reply(host.processID, host.claim(self))
        }

        func recognise(_ image: Data, reply: @escaping @Sendable (Data) -> Void) {
            lock.lock()
            let first = !started
            started = true
            lock.unlock()
            guard first, host.owns(self) else { return reply(TextRecognitionServiceReply.rejected.encoded()) }
            let recogniseImage = host.recogniseImage
            Task.detached(priority: .userInitiated) {
                do throws(TextRecognitionError) {
                    reply(TextRecognitionServiceReply.lines(try await recogniseImage(image)).encoded())
                } catch {
                    reply(TextRecognitionServiceReply.failed(error).encoded())
                }
            }
        }

        func finish() {
            if host.owns(self) { host.exitProcess() }
        }

        func connectionEnded() {
            if host.owns(self) { host.exitProcess() }
        }
    }
}
