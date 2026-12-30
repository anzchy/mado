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

@Suite(.serialized) struct Issue993Fix1TransportAdmissionTests {
    @Test(.timeLimit(.minutes(2)))
    func issue993Fix1InvalidRunAtRealTransportStartSendsNoRequestOrBody() async {
        Stub890.reset([.respond(200, Data("{}".utf8))])
        let gate = StartGate993Fix1()
        let validity = Validity993Fix1()
        let service = TableRecognitionService(settings: Settings993Fix1(), credentials: Keys993Fix1(),
            transport: transport890(), report: { _ in })
        let run = Task {
            await service.recognise(TableRecognitionSample.png, willSend: { await gate.pause() },
                loading: {}, validBeforeSend: { validity.isCurrent() })
        }
        await gate.waitForEntry()
        #expect(Stub890.requests.isEmpty)
        validity.invalidate()
        await gate.release()
        let result = await run.value
        #expect(result == .cancelled)
        #expect(Stub890.requests.isEmpty, "the URLProtocol must see no request or body bytes")

        Stub890.reset([.respond(200, Data("{}".utf8))])
        let fresh = TableRecognitionService(settings: Settings993Fix1(), credentials: Keys993Fix1(),
            transport: transport890(), report: { _ in })
        _ = await fresh.recognise(TableRecognitionSample.png, willSend: {}, loading: {},
            validBeforeSend: { true })
        #expect(Stub890.requests.count == 1)
        #expect(Stub890.requests.first?.body.isEmpty == false)
    }
}
