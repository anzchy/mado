import Foundation
import Testing
@testable import MadoApplication

private actor Runner1186: BaiduRecognitionTestRunning {
    var result: BaiduRecognitionTestResult
    private(set) var calls = 0
    init(_ result: BaiduRecognitionTestResult) { self.result = result }
    func runTest(credentials: CloudCredentials) async -> BaiduRecognitionTestResult {
        calls += 1
        return result
    }
}

struct Class1186: Sendable, CustomTestStringConvertible {
    let result: BaiduRecognitionTestResult
    let status: CloudRecognitionTestStatus
    var testDescription: String { "\(result)" }
}

@Test(.timeLimit(.minutes(2)), arguments: [
    Class1186(result: .authenticationFailed, status: .authenticationFailed),
    Class1186(result: .noPermission, status: .noPermission),
    Class1186(result: .quotaLimitReached, status: .quotaLimitReached),
    Class1186(result: .tooManyRequests, status: .tooManyRequests),
    Class1186(result: .baiduUnreachable, status: .baiduUnreachable),
    Class1186(result: .offline, status: .offline),
])
func issue1186EachProviderClassReachesSettingsUnchanged(_ item: Class1186) async throws {
    let preferences = MemoryCloudRecognitionPreferences()
    let secrets = FakeSecretStore()
    let runner = Runner1186(item.result)
    let model = CloudRecognitionSettingsModel(preferences: preferences,
        keys: BaiduCloudCredentialStore(secrets: secrets), testRunner: runner)
    try await model.saveKeys(apiKey: "ak-1186", secretKey: "sk-1186")
    #expect(await model.answerConsent(granted: true) == .enabled)
    let beforeKeys = await secrets.items
    let beforeSwitch = await preferences.enabled
    let beforeConsent = await preferences.record
    #expect(await model.test() == item.status)
    #expect(await model.state().test == item.status)
    #expect(await runner.calls == 1)
    #expect(await secrets.items == beforeKeys)
    #expect(await preferences.enabled == beforeSwitch)
    #expect(await preferences.record == beforeConsent)
}
