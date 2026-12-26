import Foundation
import MadoApplication

/// The service side (#1107, ADR-0024). Stub (i1107-WI-2b): signatures only.
public final class TextRecognitionServiceHost: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public typealias Recognise = @Sendable (Data) async throws(TextRecognitionError) -> [TextRecognitionLine]
    public typealias Schedule = @Sendable (Duration, @escaping @Sendable () -> Void) -> Void

    private let processID: Int32

    public init(processID: Int32, recognise: @escaping Recognise, idleLimit: Duration = .seconds(60),
                exitGrace: Duration = .seconds(1), schedule: @escaping Schedule = TextRecognitionServiceHost.later,
                exit: @escaping @Sendable () -> Void) {
        self.processID = processID
    }

    /// Runs `action` after `delay`.
    public static let later: Schedule = { delay, action in
        Task.detached { try? await Task.sleep(for: delay); action() }
    }

    public static func bundled(failingImage: Data? = nil) -> TextRecognitionServiceHost {
        TextRecognitionServiceHost(processID: getpid(), recognise: { _ throws(TextRecognitionError) in [] }, exit: {})
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let session = makeSession()
        connection.exportedInterface = TextRecognitionServiceInterface.make()
        connection.exportedObject = session
        connection.resume()
        return true
    }

    func makeSession() -> Session { Session(host: self) }

    final class Session: NSObject, TextRecognitionServiceXPC, @unchecked Sendable {
        private let host: TextRecognitionServiceHost
        init(host: TextRecognitionServiceHost) { self.host = host }
        func begin(reply: @escaping @Sendable (Int32, UInt64) -> Void) { reply(host.processID, 0) }
        func recognise(_ token: UInt64, image: Data, reply: @escaping @Sendable (Data) -> Void) {
            reply(TextRecognitionServiceReply.rejected.encoded())
        }
        func connectionEnded() {}
    }
}
