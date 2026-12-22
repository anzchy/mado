import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

// #1185 fix round 1 (gM1, gM3, oM2, oL2): the real settings model over the real Baidu provider, with a transport that
// holds the token request until the test lets it go. Whatever changes while the token is being fetched, no OCR
// upload may follow; a cancelled Test logs nothing; a failed Test's log line says it was a Test.

/// Records every request; the first one waits for `release()` when `holdFirst`.
private actor GatedHTTP: HTTPTransport {
    private(set) var requests: [URLRequest] = []
    private var responses: [Result<HTTPResponse, URLError>]
    private let holdFirst: Bool
    private var gate: CheckedContinuation<Void, Never>?
    init(_ responses: [Result<HTTPResponse, URLError>], holdFirst: Bool = true) {
        self.responses = responses
        self.holdFirst = holdFirst
    }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        requests.append(request)
        // Like a server that answers even after the caller gave up: the transport itself ignores cancellation.
        if holdFirst, requests.count == 1 { await withCheckedContinuation { gate = $0 } }
        return try responses.removeFirst().get()
    }
    var holding: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }
}

private actor Secrets: CloudSecretStorePort {
    var items: [String: String] = [:]
    func secret(service: String, account: String) async throws(CloudSecretStoreError) -> String? { items[account] }
    func setSecret(_ value: String, service: String, account: String) async throws(CloudSecretStoreError) {
        items[account] = value
    }
    func removeSecret(service: String, account: String) async throws(CloudSecretStoreError) { items[account] = nil }
}

private actor Preferences: CloudRecognitionPreferencePort {
    var enabled = false
    var record: CloudRecognitionConsentRecord?
    func isEnabled() async -> Bool { enabled }
    func setEnabled(_ enabled: Bool) async { self.enabled = enabled }
    func consentRecord() async -> CloudRecognitionConsentRecord? { record }
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async { self.record = record }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CloudFailureDetail] = []
    func append(_ detail: CloudFailureDetail) { lock.lock(); items.append(detail); lock.unlock() }
    var details: [CloudFailureDetail] { lock.lock(); defer { lock.unlock() }; return items }
}

private func reply(_ text: String, status: Int = 200) -> Result<HTTPResponse, URLError> {
    .success(.init(statusCode: status, body: Data(text.utf8)))
}

private let token = reply(#"{"access_token":"FRESH-TOKEN","expires_in":3600}"#)
private let oneWord = reply(#"{"words_result":[{"words":"Mado"}],"words_result_num":1}"#)
private let keys = CloudCredentials(apiKey: "AK-1185-cancel", secretKey: "SK-1185-cancel")

private func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 1_000_000)
    }
    Issue.record("condition not met")
}

/// What can happen while Baidu is still issuing the Test's token.
enum Issue1185TokenStageChange: String, CaseIterable, CustomTestStringConvertible {
    case disable, removeKeys, saveKeys, requestEnable, answerConsent, cancelTest, callerCancels
    var testDescription: String { rawValue }
}

@Test(.timeLimit(.minutes(2)), arguments: Issue1185TokenStageChange.allCases)
func issue1185ChangeDuringTheTokenFetchSendsNoOCR(_ change: Issue1185TokenStageChange) async throws {
    let http = GatedHTTP([token, oneWord])
    let log = Log()
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    let model = CloudRecognitionSettingsModel(preferences: Preferences(), keys: BaiduCloudCredentialStore(secrets: Secrets()),
                                              testRunner: provider)
    try await model.saveKeys(apiKey: keys.apiKey, secretKey: keys.secretKey)
    #expect(await model.answerConsent(granted: true) == .enabled)
    let running = Task { await model.test() }
    try await waitUntil { await http.holding }
    switch change {
    case .disable: await model.disable()
    case .removeKeys: try await model.removeKeys()
    case .saveKeys: try await model.saveKeys(apiKey: "AK-1185-other", secretKey: "SK-1185-other")
    case .requestEnable: _ = await model.requestEnable()
    case .answerConsent: _ = await model.answerConsent(granted: true)
    case .cancelTest: await model.cancelTest()
    case .callerCancels: running.cancel()
    }
    await http.release()
    #expect(await running.value == nil)
    // Only the token request: the sample never reaches Baidu's OCR endpoint after the change.
    let requests = await http.requests
    #expect(requests.count == 1)
    #expect(requests.allSatisfy { $0.url?.path == "/oauth/2.0/token" })
    #expect(log.details.isEmpty)
    #expect(await model.state().test == nil)
}

@Test(.timeLimit(.minutes(2)))
func issue1185ProviderCancelledBetweenTokenAndOCRUploadsNothing() async throws {
    let http = GatedHTTP([token, oneWord])
    let log = Log()
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    let running = Task { await provider.runTest(credentials: keys) }
    try await waitUntil { await http.holding }
    running.cancel()
    await http.release()
    #expect(await running.value == .cancelled)
    #expect(await http.requests.count == 1)
    #expect(log.details.isEmpty)
}

@Test(.timeLimit(.minutes(2)), arguments: [0, 1])
func issue1185TransportCancelledIsCancelledAndLogsNothing(_ failingRequest: Int) async throws {
    // URLSession reports a cancelled request as URLError.cancelled: at the token or at the OCR request.
    let responses: [Result<HTTPResponse, URLError>] = failingRequest == 0 ? [.failure(URLError(.cancelled))]
        : [token, .failure(URLError(.cancelled))]
    let http = GatedHTTP(responses, holdFirst: false)
    let log = Log()
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    #expect(await provider.runTest(credentials: keys) == .cancelled)
    #expect(await http.requests.count == failingRequest + 1)
    #expect(log.details.isEmpty)
}

@Test(.timeLimit(.minutes(2)))
func issue1185FailedTestLogLineSaysTest() async throws {
    // oL2: the same bounded facts, plus what the attempt was for; a failed recognition keeps its line as it was.
    let log = Log()
    let http = GatedHTTP([token, reply(#"{"error_code":110,"error_msg":"SK-1185-cancel"}"#),
                          token, reply(#"{"error_code":110,"error_msg":"SK-1185-cancel"}"#)], holdFirst: false)
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    #expect(await provider.runTest(credentials: keys) == .authenticationFailed)
    let image = BaiduTextRecognitionSample.png
    await #expect(throws: TextRecognitionError.self) { try await provider.recognise(image, credentials: keys) }
    let details = log.details
    try #require(details.count == 2)
    #expect(details[0] == CloudFailureDetail(stage: .recognition, httpStatus: 200, errorCode: 110, reason: .auth,
                                             purpose: .test, testClass: "authentication_failed"))
    #expect(details[0].logMessage == "baidu purpose=test class=authentication_failed stage=recognition http=200 error_code=110 reason=auth")
    #expect(details[1] == CloudFailureDetail(stage: .recognition, httpStatus: 200, errorCode: 110, reason: .auth))
    #expect(details[1].logMessage == "baidu stage=recognition http=200 error_code=110 reason=auth")
    for line in details.map(\.logMessage) {
        for secret in [keys.apiKey, keys.secretKey, "FRESH-TOKEN"] { #expect(!line.contains(secret)) }
    }
}
