import Foundation
import Testing
@testable import MadoApplication
@testable import MadoInfrastructure

private actor StartGate993Fix1 {
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var entered = false

    func pause() async {
        entered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitForEntry() async {
        if entered { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private actor Settings993Fix1: TableRecognitionSettings {
    func options() -> TableRecognitionOptions {
        TableRecognitionOptions(cloudEnabled: true, endpoint: .deepSeek,
            consent: TableRecognitionConsentRecord(host: "api.deepseek.com", granted: true))
    }
}

private actor Keys993Fix1: TableRecognitionCredentialStore {
    func accessKey(for endpoint: TableRecognitionEndpoint) -> String? { "test-key" }
}

private final class Validity993Fix1: @unchecked Sendable {
    private let lock = NSLock()
    private var current = true
    func invalidate() { lock.lock(); current = false; lock.unlock() }
    func isCurrent() -> Bool { lock.lock(); defer { lock.unlock() }; return current }
}

/// Private to this case: other parallel transport suites never reset its request log.
private final class Protocol993Fix1: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seenBodies: [Data] = []
    static func reset() { lock.lock(); seenBodies = []; lock.unlock() }
    static var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return seenBodies }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.lock.lock(); Self.seenBodies.append(body); Self.lock.unlock()
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func transport993Fix1() -> URLSessionHTTPTransport {
    URLSessionHTTPTransport(timeout: 20, protocolClasses: [Protocol993Fix1.self])
}

@Suite(.serialized) struct Issue993Fix1TransportAdmissionTests {
    @Test(.timeLimit(.minutes(2)))
    func issue993Fix1InvalidRunAtRealTransportStartSendsNoRequestOrBody() async {
        Protocol993Fix1.reset()
        let gate = StartGate993Fix1()
        let validity = Validity993Fix1()
        let service = TableRecognitionService(settings: Settings993Fix1(), credentials: Keys993Fix1(),
            transport: transport993Fix1(), report: { _ in })
        let run = Task {
            await service.recognise(TableRecognitionSample.png, willSend: { await gate.pause() },
                loading: {}, validBeforeSend: { validity.isCurrent() })
        }
        await gate.waitForEntry()
        #expect(Protocol993Fix1.bodies.isEmpty)
        validity.invalidate()
        await gate.release()
        let result = await run.value
        #expect(result == .cancelled)
        #expect(Protocol993Fix1.bodies.isEmpty, "the URLProtocol must see no request or body bytes")

        Protocol993Fix1.reset()
        let fresh = TableRecognitionService(settings: Settings993Fix1(), credentials: Keys993Fix1(),
            transport: transport993Fix1(), report: { _ in })
        _ = await fresh.recognise(TableRecognitionSample.png, willSend: {}, loading: {},
            validBeforeSend: { true })
        #expect(Protocol993Fix1.bodies.count == 1)
        #expect(Protocol993Fix1.bodies.first?.isEmpty == false)
    }
}
