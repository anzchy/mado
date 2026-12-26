import Foundation
import MadoApplication

/// The bundled XPC service that recognises one image in a fresh process (#1107, ADR-0024).
public enum TextRecognitionServiceName {
    /// The service's bundle identifier; Mado.app and MadoCaptureHelper.app each embed a copy.
    public static let bundled = "io.github.anzchy.mado.text-recognition"
}

/// The service's XPC interface. A client calls `begin` once; only an accepted `begin` may send `recognise`. `finish`
/// ends the service process.
@objc public protocol TextRecognitionServiceXPC {
    func begin(reply: @escaping @Sendable (Int32, Bool) -> Void)
    func recognise(_ image: Data, reply: @escaping @Sendable (Data) -> Void)
    func finish()
}

public enum TextRecognitionServiceInterface {
    public static func make() -> NSXPCInterface { NSXPCInterface(with: TextRecognitionServiceXPC.self) }
}

/// What the service answers to `recognise`, as bytes (binary property list, exact doubles, line order kept).
public enum TextRecognitionServiceReply: Sendable {
    case lines([TextRecognitionLine])
    case failed(TextRecognitionError)
    /// The process has already taken a request, or this connection's `begin` was not accepted.
    case rejected

    public func encoded() -> Data { Data() }
    public static func decode(_ data: Data) -> TextRecognitionServiceReply? { nil }
}
