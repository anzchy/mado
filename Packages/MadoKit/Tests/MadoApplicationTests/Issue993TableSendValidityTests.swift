import Foundation
import Testing
@testable import MadoApplication

@Test(.timeLimit(.minutes(2)))
func issue993ServiceChecksRunValidityAfterPreparationBeforeTransport() async {
    let refusedTransport = RecordingTransport869()
    let refused = TableRecognitionService(settings: FakeTableSettings869(.default869),
        credentials: FakeTableKeys869(), transport: refusedTransport)
    let stale = await refused.recognise(makePNG869(4, 3), willSend: {}, loading: {}, validBeforeSend: { false })
    #expect(stale == .cancelled)
    #expect(await refusedTransport.callCount == 0)

    let admittedTransport = RecordingTransport869()
    let admitted = TableRecognitionService(settings: FakeTableSettings869(.default869),
        credentials: FakeTableKeys869(), transport: admittedTransport)
    let current = await admitted.recognise(makePNG869(4, 3), willSend: {}, loading: {}, validBeforeSend: { true })
    guard case .table = current else { Issue.record("current image was not recognised"); return }
    #expect(await admittedTransport.callCount == 1)
}
