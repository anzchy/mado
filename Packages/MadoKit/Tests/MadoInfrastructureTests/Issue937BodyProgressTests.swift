import Foundation
import Testing
@testable import MadoInfrastructure

private final class BodyReports937: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

extension Issue890TransportTests {
    @Test(.timeLimit(.minutes(2)))
    func issue937FirstPositiveBodyProgressReportsImageSentOnce() {
        let reports = BodyReports937()
        let delegate = RedirectRefusal(onBodySend: { reports.record() })
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://api.deepseek.com/chat/completions")!)
        delegate.urlSession(session, task: task, didSendBodyData: 0, totalBytesSent: 0, totalBytesExpectedToSend: 100)
        delegate.urlSession(session, task: task, didSendBodyData: 20, totalBytesSent: 20, totalBytesExpectedToSend: 100)
        delegate.urlSession(session, task: task, didSendBodyData: 80, totalBytesSent: 100, totalBytesExpectedToSend: 100)
        #expect(reports.total == 1, "the first body-send event reports the sent line once")
        task.cancel()
        session.invalidateAndCancel()
    }
}
