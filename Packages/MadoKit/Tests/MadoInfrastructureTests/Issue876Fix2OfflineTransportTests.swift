import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

/// A URLProtocol failure on the real transport. Reading the request body in the handler is not
/// evidence that URLSession sent it over a connection.
private final class OfflineProtocol876: URLProtocol, @unchecked Sendable {
    enum Mode { case beforeBody(URLError.Code), afterBody }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var mode: Mode = .beforeBody(.notConnectedToInternet)
    nonisolated(unsafe) private static var observedBytes = 0

    static func prepare(_ mode: Mode) {
        lock.lock(); defer { lock.unlock() }
        self.mode = mode
        observedBytes = 0
    }

    static var bodyBytes: Int { lock.lock(); defer { lock.unlock() }; return observedBytes }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock(); let mode = Self.mode; Self.lock.unlock()
        switch mode {
        case .beforeBody(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .afterBody:
            var bytes = request.httpBody?.count ?? 0
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    bytes += count
                }
                stream.close()
            }
            Self.lock.lock(); Self.observedBytes = bytes; Self.lock.unlock()
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        }
    }

    override func stopLoading() {}
}

private final class ProgressCount946: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite(.serialized)
struct Issue876Fix2OfflineTransportTests {
    @Test(.timeLimit(.minutes(2)))
    func issue946Fix1ConnectionLostBeforeProgressIsPossiblyPartlySent() async throws {
        let transport = URLSessionHTTPTransport(timeout: 20, protocolClasses: [OfflineProtocol876.self])
        let service = TableRecognitionService(settings: Settings890(), credentials: Keys890(), transport: transport)
        let progress = ProgressCount946()
        OfflineProtocol876.prepare(.beforeBody(.networkConnectionLost))
        let image = try png890(width: 3, height: 2)
        #expect(await service.recognise(image, willSend: {}, loading: { progress.record() })
                == .failed(.offlineAfterStart))
        #expect(progress.total == 0)
        #expect(OfflineProtocol876.bodyBytes == 0)
    }

    @Test(.timeLimit(.minutes(2)))
    func issue876Fix2ProductionOfflineClassifiesBeforeAndAfterBody() async throws {
        let transport = URLSessionHTTPTransport(timeout: 20, protocolClasses: [OfflineProtocol876.self])
        let service = TableRecognitionService(settings: Settings890(), credentials: Keys890(), transport: transport)
        let image = try png890(width: 3, height: 2)
        for code in [URLError.Code.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff] {
            OfflineProtocol876.prepare(.beforeBody(code))
            #expect(await service.recognise(image) == .failed(.offline), "\(code.rawValue) before body")
            #expect(OfflineProtocol876.bodyBytes == 0)
        }
        OfflineProtocol876.prepare(.afterBody)
        #expect(await service.recognise(image) == .failed(.offlineAfterStart))
        #expect(OfflineProtocol876.bodyBytes > 0)
    }
}
