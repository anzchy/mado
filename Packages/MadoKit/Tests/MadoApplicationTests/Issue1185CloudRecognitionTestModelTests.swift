import Foundation
import Testing
@testable import MadoApplication

// #1185 (spec #1183, seam 1): the Baidu settings model's Test. A fake test runner stands in for Baidu; preferences
// and keys live in memory. Each test asserts what the user would see (the status) and what was sent (runner calls).

/// Records each call; with `hold`, a call waits for `release()` so a test can act while it runs.
private actor FakeTestRunner: BaiduRecognitionTestRunning {
    private(set) var calls: [CloudCredentials] = []
    private var results: [BaiduRecognitionTestResult]
    private let hold: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ results: [BaiduRecognitionTestResult] = [], hold: Bool = false) {
        self.results = results
        self.hold = hold
    }

    func runTest(credentials: CloudCredentials) async -> BaiduRecognitionTestResult {
        calls.append(credentials)
        if hold { await withCheckedContinuation { waiting.append($0) } }
        if Task.isCancelled {
            cancelled += 1
            return .cancelled
        }
        return results.isEmpty ? .passed : results.removeFirst()
    }

    func release() {
        for continuation in waiting { continuation.resume() }
        waiting = []
    }

    var started: Int { calls.count }
    /// Runs that found themselves cancelled when Baidu would have been asked: the model stopped them.
    private(set) var cancelled = 0
}

private struct Fixture {
    let model: CloudRecognitionSettingsModel
    let preferences: MemoryCloudRecognitionPreferences
    let secrets: FakeSecretStore
    let runner: FakeTestRunner
}

private let consentDay = Date(timeIntervalSince1970: 1_763_000_000)

private func fixture(_ results: [BaiduRecognitionTestResult] = [], hold: Bool = false) -> Fixture {
    let preferences = MemoryCloudRecognitionPreferences()
    let secrets = FakeSecretStore()
    let runner = FakeTestRunner(results, hold: hold)
    let model = CloudRecognitionSettingsModel(preferences: preferences, keys: BaiduCloudCredentialStore(secrets: secrets),
                                              testRunner: runner, now: { consentDay })
    return Fixture(model: model, preferences: preferences, secrets: secrets, runner: runner)
}

/// Keys saved, consent given and the switch on: the only state in which Test sends anything.
private func ready(_ results: [BaiduRecognitionTestResult] = [], hold: Bool = false) async throws -> Fixture {
    let f = fixture(results, hold: hold)
    try await f.model.saveKeys(apiKey: " AK1234567890 ", secretKey: "SK-secret")
    #expect(await f.model.answerConsent(granted: true) == .enabled)
    return f
}

private func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    Issue.record("condition not met")
}

/// What Test must never change: the switch, the consent answer and the saved keys.
private struct Settings: Equatable {
    let enabled: Bool
    let record: CloudRecognitionConsentRecord?
    let keys: [FakeSecretStore.Key: String]
}

private func settings(_ f: Fixture) async -> Settings {
    Settings(enabled: await f.preferences.enabled, record: await f.preferences.record, keys: await f.secrets.items)
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestWithoutKeysSendsNothing() async throws {
    let f = fixture()
    // Even with the switch recorded on and consent given, no saved keys means nothing to test.
    await f.preferences.setEnabled(true)
    await f.preferences.setConsentRecord(CloudRecognitionConsentRecord(granted: true, date: consentDay))
    let before = await settings(f)
    #expect(await f.model.state().canTest == false)
    #expect(await f.model.test() == nil)
    #expect(await f.runner.started == 0)
    #expect(await f.model.state().test == nil)
    #expect(await settings(f) == before)
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestWithSwitchOffSendsNothing() async throws {
    let f = try await ready()
    await f.model.disable()
    let before = await settings(f)
    #expect(await f.model.state().canTest)
    #expect(await f.model.test() == .cloudOff)
    #expect(await f.runner.started == 0)
    #expect(await f.model.state().test == .cloudOff)
    #expect(await settings(f) == before)
}

@Test(.timeLimit(.minutes(2)), arguments: [nil, false])
func issue1185TestWithoutConsentSendsNothing(_ granted: Bool?) async throws {
    let f = fixture()
    try await f.model.saveKeys(apiKey: "AK1234567890", secretKey: "SK-secret")
    // The inconsistent state "switch recorded on, no consent" counts as switch off (owner 「去掉，没同意就不发送」).
    await f.preferences.setEnabled(true)
    if let granted { await f.preferences.setConsentRecord(CloudRecognitionConsentRecord(granted: granted, date: consentDay)) }
    let before = await settings(f)
    #expect(await f.model.test() == .cloudOff)
    #expect(await f.runner.started == 0)
    #expect(await f.model.state().test == .cloudOff)
    #expect(await settings(f) == before)
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestReportsTheRunnersResultForTheSavedKeys() async throws {
    let f = try await ready([.passed, .other])
    let before = await settings(f)
    #expect(await f.model.test() == .passed)
    #expect(await f.model.state().test == .passed)
    #expect(await f.model.test() == .undetermined)
    #expect(await f.model.state().test == .undetermined)
    // The saved (trimmed) pair, not anything typed: the only keys the model has.
    #expect(await f.runner.calls == Array(repeating: CloudCredentials(apiKey: "AK1234567890", secretKey: "SK-secret"),
                                          count: 2))
    #expect(await settings(f) == before)
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestWithoutARunnerIsNotPassed() async throws {
    // A model built without a runner (the Settings preview) has no way to reach Baidu: 「测试未通过」, never ✓.
    let preferences = MemoryCloudRecognitionPreferences()
    let model = CloudRecognitionSettingsModel(preferences: preferences,
                                              keys: BaiduCloudCredentialStore(secrets: FakeSecretStore()),
                                              now: { consentDay })
    try await model.saveKeys(apiKey: "AK1234567890", secretKey: "SK-secret")
    #expect(await model.answerConsent(granted: true) == .enabled)
    #expect(await model.test() == .undetermined)
    #expect(await model.state().test == .undetermined)
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestingStatusWhileRunning() async throws {
    let f = try await ready([.passed], hold: true)
    let running = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 1 }
    #expect(await f.model.state().test == .testing)
    await f.runner.release()
    #expect(await running.value == .passed)
    #expect(await f.model.state().test == .passed)
}

@Test(.timeLimit(.minutes(2)))
func issue1185CancelReportsNothing() async throws {
    let f = try await ready([.passed], hold: true)
    let before = await settings(f)
    let running = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 1 }
    running.cancel()
    await f.runner.release()
    #expect(await running.value == nil)
    #expect(await f.model.state().test == nil)
    #expect(await settings(f) == before)
}

/// The changes that make a result stale: keys saved or removed, the switch or consent touched, Settings closed.
enum Issue1185Change: String, CaseIterable, CustomTestStringConvertible {
    case saveKeys, removeKeys, disable, requestEnable, answerConsent, closeSettings
    var testDescription: String { rawValue }

    func apply(to model: CloudRecognitionSettingsModel) async throws {
        switch self {
        case .saveKeys: try await model.saveKeys(apiKey: "AK-other-0000", secretKey: "SK-other")
        case .removeKeys: try await model.removeKeys()
        case .disable: await model.disable()
        case .requestEnable: _ = await model.requestEnable()
        case .answerConsent: _ = await model.answerConsent(granted: true)
        case .closeSettings: await model.cancelTest()
        }
    }
}

@Test(.timeLimit(.minutes(2)), arguments: Issue1185Change.allCases)
func issue1185ChangeDuringTestDiscardsItsResult(_ change: Issue1185Change) async throws {
    let f = try await ready([.passed], hold: true)
    let running = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 1 }
    try await change.apply(to: f.model)
    #expect(await f.model.state().test == nil)
    await f.runner.release()
    #expect(await running.value == nil)
    #expect(await f.model.state().test == nil)
}

@Test(.timeLimit(.minutes(2)), arguments: Issue1185Change.allCases)
func issue1185ChangeDuringTestCancelsTheRunner(_ change: Issue1185Change) async throws {
    // Fix r1 gM1: the model stops the runner itself, so nothing more goes to Baidu after the change; dropping the
    // result alone would still let the OCR upload happen.
    let f = try await ready([.passed], hold: true)
    let running = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 1 }
    try await change.apply(to: f.model)
    await f.runner.release()
    #expect(await running.value == nil)
    #expect(await f.runner.cancelled == 1)
    #expect(await f.model.state().test == nil)
}

@Test(.timeLimit(.minutes(2)))
func issue1185ANewTestCancelsTheRunningOne() async throws {
    let f = try await ready([.passed, .passed], hold: true)
    let first = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 1 }
    let second = Task { await f.model.test() }
    try await waitUntil { await f.runner.started == 2 }
    await f.runner.release()
    #expect(await first.value == nil)
    #expect(await second.value == .passed)
    #expect(await f.runner.cancelled == 1)
    #expect(await f.model.state().test == .passed)
}

@Test(.timeLimit(.minutes(2)), arguments: Issue1185Change.allCases)
func issue1185ChangeAfterTestClearsTheResult(_ change: Issue1185Change) async throws {
    let f = try await ready([.passed])
    #expect(await f.model.test() == .passed)
    try await change.apply(to: f.model)
    #expect(await f.model.state().test == nil)
}

@Test(.timeLimit(.minutes(2)))
func issue1185ResultsAreNotKeptByANewModel() async throws {
    // A relaunch builds a new model over the same preferences and keys: no result survives it.
    let f = try await ready([.passed])
    #expect(await f.model.test() == .passed)
    let relaunched = CloudRecognitionSettingsModel(preferences: f.preferences,
                                                   keys: BaiduCloudCredentialStore(secrets: f.secrets),
                                                   testRunner: f.runner)
    #expect(await relaunched.state().test == nil)
}
