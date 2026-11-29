import Foundation
import Testing
@testable import MadoApplication

private actor OfflineTransport876: HTTPTransport {
    let reportsLoad: Bool
    let error: URLError
    private(set) var count = 0

    init(reportsLoad: Bool, error: URLError) {
        self.reportsLoad = reportsLoad
        self.error = error
    }

    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        count += 1
        throw error
    }

    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        if reportsLoad { onLoad() }
        return try await send(request, to: destination)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue876Fix1OfflineFailureCarriesWhetherTheLoadStarted() async {
    let before = OfflineTransport876(reportsLoad: false, error: URLError(.notConnectedToInternet))
    let after = OfflineTransport876(reportsLoad: true, error: URLError(.networkConnectionLost))
    let settings = FakeTableSettings869()
    let keys = FakeTableKeys869()
    let prestart = await TableRecognitionService(settings: settings, credentials: keys, transport: before,
        report: { _ in }).recognise(makePNG869(4, 3))
    let midSend = await TableRecognitionService(settings: settings, credentials: keys, transport: after,
        report: { _ in }).recognise(makePNG869(4, 3))
    #expect(prestart == .failed(.offline))
    #expect(midSend == .failed(.offlineAfterStart))
    #expect(await before.count == 1)
    #expect(await after.count == 1)
}
