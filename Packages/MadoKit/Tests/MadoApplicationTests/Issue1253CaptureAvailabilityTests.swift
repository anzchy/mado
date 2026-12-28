import Foundation
import Testing
import MadoApplication

private final class Availability1253Output: @unchecked Sendable {
    private let lock = NSLock()
    private var value: CaptureCloudAvailability?
    func set(_ state: CaptureCloudAvailability) { lock.withLock { value = state } }
    func get() -> CaptureCloudAvailability? { lock.withLock { value } }
}

@Test(.timeLimit(.minutes(2))) func issue1253CaptureAvailabilityDecisionTable() async {
    let viewer: [(String, CloudRecognitionConsentRecord?)] = [
        ("none", nil),
        ("viewer declined", .init(granted: false, date: Date())),
        ("old viewer", .init(granted: true, date: Date())),
        ("full consent", .init(granted: true, date: Date(), includesCaptures: true))
    ]
    for enabled in [false, true] {
        for keys in [false, true] {
            for (name, record) in viewer {
                for answer in [CaptureConsentAnswer.notAsked, .included, .declined] {
                    let output = Availability1253Output()
                    let refresher = CaptureCloudAvailabilityRefresher(isEnabled: { enabled },
                        consent: { record }, captureAnswer: { answer }, hasKeys: { keys },
                        publishState: { output.set($0) })
                    await refresher.refresh()
                    let expected: CaptureCloudAvailability =
                        !enabled || !keys || record?.granted != true ? .off :
                        answer == .included ? .allowed : answer == .notAsked ? .ask : .off
                    #expect(output.get() == expected, "\(enabled) \(keys) \(name) \(answer)")
                }
            }
        }
    }
}
