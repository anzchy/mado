import Foundation
import MadoApplication

/// The service side (#1107): one request per process. The first accepted `begin` claims the process; every later
/// `begin` is rejected, so no request ever reaches a process that has recognised before. `finish`, or the end of the
/// claiming connection, ends the process.
public final class TextRecognitionServiceHost: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    public typealias Recognise = @Sendable (Data) async throws(TextRecognitionError) -> [TextRecognitionLine]

    public init(processID: Int32, recognise: @escaping Recognise, exit: @escaping @Sendable () -> Void) {}

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        false
    }

    /// One connection's exported object.
    func makeSession() -> Session { Session() }

    final class Session: NSObject, TextRecognitionServiceXPC, @unchecked Sendable {
        func begin(reply: @escaping @Sendable (Int32, Bool) -> Void) {}
        func recognise(_ image: Data, reply: @escaping @Sendable (Data) -> Void) {}
        func finish() {}
        func connectionEnded() {}
    }
}
