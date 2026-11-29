import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

private final class LoadReports937: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

extension Issue890TransportTests {
    @MainActor @Test(.timeLimit(.minutes(2)))
    func issue937CancelledAtURLProtocolEntryNeverReportsImageSent() async throws {
        let reports = LoadReports937()
        let box = TaskBox890()
        // URLProtocol receives the request but is cancelled before it answers or transfers any body bytes.
        // CFNetwork does not report body-send progress when this stub reads the request's body stream.
        Stub890.reset([.hang], afterRecord: { box.cancel() })
        let service = tableService890()
        let image = try png890(width: 3, height: 2)
        let task = Task { await service.recognise(image, willSend: {}, loading: { reports.record() }) }
        box.set(task)
        #expect(await task.value == .cancelled)
        #expect(Stub890.requests.count == 1)
        #expect(reports.total == 0, "a cancelled load must never claim that image bytes were sent")
    }
}
