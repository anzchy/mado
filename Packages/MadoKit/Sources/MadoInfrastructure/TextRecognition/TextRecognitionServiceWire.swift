import Foundation
import MadoApplication

/// The bundled XPC service that recognises an image outside the App's process (#1107, ADR-0024).
public enum TextRecognitionServiceName {
    /// The service's bundle identifier; Mado.app and MadoCaptureHelper.app each embed a copy.
    public static let bundled = "io.github.anzchy.mado.text-recognition"
}

/// The service's XPC interface. `begin` asks the process to take one request and answers with its process ID and a
/// token; token 0 means it takes no more (its recogniser failed, or it is ending), so the client goes to a new process.
/// `recognise` sends the image under a taken token, once.
@objc public protocol TextRecognitionServiceXPC {
    func begin(reply: @escaping @Sendable (Int32, UInt64) -> Void)
    func recognise(_ token: UInt64, image: Data, reply: @escaping @Sendable (Data) -> Void)
    func cancel(_ token: UInt64)
}

public enum TextRecognitionServiceInterface {
    public static func make() -> NSXPCInterface { NSXPCInterface(with: TextRecognitionServiceXPC.self) }
}

/// What the service answers to `recognise`, as bytes (binary property list, exact doubles, line order kept).
public enum TextRecognitionServiceReply: Sendable {
    case lines([TextRecognitionLine])
    case failed(TextRecognitionError)
    /// The token is unknown, belongs to another connection, or was already used.
    case rejected

    public func encoded() -> Data {
        let wire: WireReply = switch self {
        case .lines(let lines): WireReply(kind: "lines", lines: lines.map(WireLine.init), error: nil)
        case .failed(let error): WireReply(kind: "failed", lines: nil, error: WireError(error))
        case .rejected: WireReply(kind: "rejected", lines: nil, error: nil)
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try! encoder.encode(wire)
    }

    /// Nil when the bytes are not a reply.
    public static func decode(_ data: Data) -> TextRecognitionServiceReply? {
        guard let wire = try? PropertyListDecoder().decode(WireReply.self, from: data) else { return nil }
        switch wire.kind {
        case "lines":
            guard let lines = wire.lines else { return nil }
            var decoded: [TextRecognitionLine] = []
            for line in lines {
                guard let line = line.line else { return nil }
                decoded.append(line)
            }
            return .lines(decoded)
        case "failed": return wire.error?.error.map(TextRecognitionServiceReply.failed)
        case "rejected": return .rejected
        default: return nil
        }
    }
}

private struct WireReply: Codable {
    var kind: String
    var lines: [WireLine]?
    var error: WireError?
}

/// A rectangle is four doubles (x, y, width, height), each sent as its bit pattern so every value, -0.0 included,
/// arrives unchanged (a property list writes an integral double as an integer).
private struct WireLine: Codable {
    var text: String
    var box: [UInt64]
    var characterBoxes: [UInt64]

    init(_ line: TextRecognitionLine) {
        text = line.text
        box = Self.flat(line.box)
        characterBoxes = line.characterBoxes.flatMap(Self.flat)
    }

    var line: TextRecognitionLine? {
        guard box.count == 4, characterBoxes.count % 4 == 0 else { return nil }
        let characters = stride(from: 0, to: characterBoxes.count, by: 4).map { Self.rect(characterBoxes[$0..<($0 + 4)]) }
        return TextRecognitionLine(text: text, box: Self.rect(box[0..<4]), characterBoxes: characters)
    }

    private static func flat(_ rect: CGRect) -> [UInt64] {
        [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height].map { Double($0).bitPattern }
    }

    private static func rect(_ bits: ArraySlice<UInt64>) -> CGRect {
        let value = bits.map(Double.init(bitPattern:))
        return CGRect(x: value[0], y: value[1], width: value[2], height: value[3])
    }
}

private struct WireError: Codable {
    var kind: String
    var domain: String?
    var code: Int?

    init(_ error: TextRecognitionError) {
        switch error {
        case .invalidImage: kind = "invalidImage"
        case .cancelled: kind = "cancelled"
        case .recognitionFailed(let domain, let code): kind = "recognitionFailed"; self.domain = domain; self.code = code
        case .cloudAuth: kind = "cloudAuth"
        case .cloudQuota: kind = "cloudQuota"
        case .cloudOffline: kind = "cloudOffline"
        case .cloudTimeout: kind = "cloudTimeout"
        case .cloudFailure: kind = "cloudFailure"
        case .cloudImageTooLarge: kind = "cloudImageTooLarge"
        }
    }

    var error: TextRecognitionError? {
        switch kind {
        case "invalidImage": .invalidImage
        case "cancelled": .cancelled
        case "recognitionFailed": domain.flatMap { domain in code.map { .recognitionFailed(domain: domain, code: $0) } }
        case "cloudAuth": .cloudAuth
        case "cloudQuota": .cloudQuota
        case "cloudOffline": .cloudOffline
        case "cloudTimeout": .cloudTimeout
        case "cloudFailure": .cloudFailure
        case "cloudImageTooLarge": .cloudImageTooLarge
        default: nil
        }
    }
}
