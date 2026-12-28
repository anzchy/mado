import Foundation
import Testing
import MadoApplication

private final class RefreshState1252: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true
    private var published: [Bool] = []
    func read() -> Bool { lock.withLock { enabled } }
    func disable() { lock.withLock { enabled = false } }
    func publish(_ value: Bool) { lock.withLock { published.append(value) } }
    func values() -> [Bool] { lock.withLock { published } }
}

private actor HeldKeyRead1252 {
    private var entered: CheckedContinuation<Void, Never>?
    private var release: CheckedContinuation<Void, Never>?
    private var didEnter = false
    func read() async -> Bool {
        didEnter = true
        entered?.resume()
        entered = nil
        await withCheckedContinuation { release = $0 }
        return true
    }
    func waitUntilEntered() async {
        if didEnter { return }
        await withCheckedContinuation { entered = $0 }
    }
    func resume() { release?.resume(); release = nil }
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix2OlderRefreshCannotRestoreTrueAfterSwitchOff() async throws {
    let state = RefreshState1252()
    let initial = CaptureCloudAvailabilityRefresher(isEnabled: { state.read() },
        consent: { CloudRecognitionConsentRecord(granted: true, date: Date(), includesCaptures: true) },
        hasKeys: { true }, publish: { state.publish($0) })
    await initial.refresh()
    try #require(state.values() == [true])
    let held = HeldKeyRead1252()
    let refresher = CaptureCloudAvailabilityRefresher(isEnabled: { state.read() },
        consent: { CloudRecognitionConsentRecord(granted: true, date: Date(), includesCaptures: true) },
        hasKeys: { await held.read() }, publish: { state.publish($0) })
    let old = Task { await refresher.refresh() }
    await held.waitUntilEntered()
    state.disable()
    await refresher.refresh()
    await held.resume()
    await old.value
    #expect(state.values().last == false)
}

@Test(.timeLimit(.minutes(2))) func issue1252Fix3HeldKeyReadRechecksSwitchBeforePublish() async {
    let state = RefreshState1252()
    let held = HeldKeyRead1252()
    let refresher = CaptureCloudAvailabilityRefresher(isEnabled: { state.read() },
        consent: { CloudRecognitionConsentRecord(granted: true, date: Date(), includesCaptures: true) },
        hasKeys: { await held.read() }, publish: { state.publish($0) })
    let run = Task { await refresher.refresh() }
    await held.waitUntilEntered()
    state.disable()
    await held.resume()
    await run.value
    #expect(state.values() == [false])
}
