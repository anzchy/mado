import Foundation

/// The separate answer to uploading a Capture selection. Older viewer consent has no Capture answer.
public enum CaptureConsentAnswer: String, Sendable, Equatable {
    case notAsked, included, declined
}

/// The user's answer to the Cloud Recognition consent dialog, and when they gave it (ADR-0019, grilling 1.2).
public struct CloudRecognitionConsentRecord: Equatable, Sendable {
    public let granted: Bool
    public let date: Date
    /// Missing in records written before Captures were disclosed; defaults to false.
    public let includesCaptures: Bool
    public init(granted: Bool, date: Date, includesCaptures: Bool = false) {
        self.granted = granted; self.date = date; self.includesCaptures = includesCaptures
    }
}

/// The global switch and the consent answer. Never the keys: those are in the keychain only.
public protocol CloudRecognitionPreferencePort: Sendable {
    func isEnabled() async -> Bool
    func setEnabled(_ enabled: Bool) async
    func consentRecord() async -> CloudRecognitionConsentRecord?
    func setConsentRecord(_ record: CloudRecognitionConsentRecord) async
    func captureConsentAnswer() async -> CaptureConsentAnswer
    func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer) async
    func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer, ownedBy owner: UUID) async
    func restoreCaptureConsentAnswer(ifOwnedBy owner: UUID) async -> Bool
}

public extension CloudRecognitionPreferencePort {
    func captureConsentAnswer() async -> CaptureConsentAnswer {
        await consentRecord()?.includesCaptures == true ? .included : .notAsked
    }
    func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer) async {}
    func setCaptureConsentAnswer(_ answer: CaptureConsentAnswer, ownedBy owner: UUID) async {
        await setCaptureConsentAnswer(answer)
    }
    func restoreCaptureConsentAnswer(ifOwnedBy owner: UUID) async -> Bool {
        false
    }
}

extension CloudRecognitionConsent: Equatable {
    init(_ record: CloudRecognitionConsentRecord?) {
        switch record?.granted {
        case nil: self = .notAsked
        case false?: self = .declined
        case true?: self = .granted
        }
    }
}

/// What turning the switch on did: refused for want of keys, waits for consent, or turned it on.
public enum CloudRecognitionEnableResult: Equatable, Sendable { case needsKeys, needsConsent, enabled }

public struct CloudRecognitionSettingsState: Equatable, Sendable {
    /// On only when the switch is on, both keys are saved and consent was given (settings.html line 23).
    public let isOn: Bool
    public let hasKeys: Bool
    public let consent: CloudRecognitionConsent
    public let captureAnswer: CaptureConsentAnswer
    public let maskedAPIKey: String?
    /// The last Test's status (#1185); nil when none ran since the last change, or it was cancelled.
    public let test: CloudRecognitionTestStatus?
    /// Saved keys: Test is enabled (it tests only what is saved).
    public var canTest: Bool { hasKeys }
    public init(isOn: Bool, hasKeys: Bool, consent: CloudRecognitionConsent, maskedAPIKey: String?,
                test: CloudRecognitionTestStatus? = nil) {
        self.init(isOn: isOn, hasKeys: hasKeys, consent: consent, maskedAPIKey: maskedAPIKey,
                  captureAnswer: .notAsked, test: test)
    }
    public init(isOn: Bool, hasKeys: Bool, consent: CloudRecognitionConsent, maskedAPIKey: String?,
                captureAnswer: CaptureConsentAnswer, test: CloudRecognitionTestStatus? = nil) {
        self.isOn = isOn; self.hasKeys = hasKeys; self.consent = consent; self.maskedAPIKey = maskedAPIKey
        self.captureAnswer = captureAnswer
        self.test = test
    }
}

/// The rules behind Settings › Screenshots › 文字识别: the switch turns on only after both keys are saved and the
/// user agreed once; cancelling the dialog leaves it off and asks again next time; removing the keys turns it off.
/// Test (#1185, spec #1183) checks the saved keys against Baidu with a built-in sample; its result lives only in this
/// model, so a new model (a relaunch) shows none.
public actor CloudRecognitionSettingsModel {
    private let preferences: any CloudRecognitionPreferencePort
    private let keys: BaiduCloudCredentialStore
    private let now: @Sendable () -> Date
    private let testRunner: (any BaiduRecognitionTestRunning)?
    private let didChange: @Sendable () async -> Void

    /// The last Test's status, and a counter that every key, switch or consent change (and closing Settings) moves
    /// on, so a Test still in flight cannot report on settings that are no longer there.
    private var testStatus: CloudRecognitionTestStatus?
    private var generation = 0
    /// The runner's work for the current Test. Every change cancels it, so nothing more is sent to Baidu once the
    /// switch, keys or consent change or Settings closes (fix r1 gM1), not only its result dropped.
    private var running: Task<BaiduRecognitionTestResult, Never>?

    /// Without a test runner (fixtures built before #1185), Test sends nothing and reports 「测试未通过」.
    public init(preferences: any CloudRecognitionPreferencePort, keys: BaiduCloudCredentialStore,
                testRunner: (any BaiduRecognitionTestRunning)? = nil, now: @escaping @Sendable () -> Date = Date.init,
                didChange: @escaping @Sendable () async -> Void = {}) {
        self.preferences = preferences
        self.keys = keys
        self.testRunner = testRunner
        self.now = now
        self.didChange = didChange
    }

    /// Every change invalidates before it starts and again when it ends: a Test started in between read settings
    /// that were being changed.
    private func invalidateTest() {
        generation += 1
        testStatus = nil
        running?.cancel()
        running = nil
    }

    public func state() async -> CloudRecognitionSettingsState {
        let credentials = await keys.credentials()
        let consent = CloudRecognitionConsent(await preferences.consentRecord())
        let enabled = await preferences.isEnabled()
        let captureAnswer = await preferences.captureConsentAnswer()
        return CloudRecognitionSettingsState(isOn: enabled && credentials != nil && consent == .granted,
                                             hasKeys: credentials != nil, consent: consent,
                                             maskedAPIKey: credentials.map { CloudKeyMask.masked($0.apiKey) },
                                             captureAnswer: captureAnswer,
                                             test: testStatus)
    }

    /// Tests the saved keys (owner 「Test 总是重新取令牌」, 「识别到任意文字即通过」). Without saved keys there is nothing
    /// to test (nil). With the switch off or no consent, nothing is sent: 「云识别已关闭，没有发送。」 (owner 「去掉，没同意就
    /// 不发送」). A cancelled or superseded run reports nothing (nil). Never changes the switch, keys or consent.
    public func test() async -> CloudRecognitionTestStatus? {
        // A new Test stops the one before it.
        invalidateTest()
        let started = generation
        guard let credentials = await keys.credentials() else { return nil }
        let enabled = await preferences.isEnabled()
        let consent = CloudRecognitionConsent(await preferences.consentRecord())
        guard started == generation, !Task.isCancelled else { return nil }
        guard enabled, consent == .granted else {
            testStatus = .cloudOff
            return .cloudOff
        }
        guard let testRunner else {
            testStatus = .undetermined
            return .undetermined
        }
        testStatus = .testing
        let work = Task { await testRunner.runTest(credentials: credentials) }
        running = work
        // The caller cancelling (取消 in Settings) stops the runner too.
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard started == generation else { return nil }
        running = nil
        testStatus = switch result {
        case _ where Task.isCancelled, .cancelled: nil
        case .passed: .passed
        case .authenticationFailed: .authenticationFailed
        case .noPermission: .noPermission
        case .quotaLimitReached: .quotaLimitReached
        case .tooManyRequests: .tooManyRequests
        case .baiduUnreachable: .baiduUnreachable
        case .offline: .offline
        case .other: .undetermined
        }
        return testStatus
    }

    /// Settings closed: a running Test reports nothing and the last result is gone.
    public func cancelTest() { invalidateTest() }

    public func allowCaptureUpload() async {
        invalidateTest()
        await preferences.setCaptureConsentAnswer(.included)
        await didChange()
    }

    public func requestEnable() async -> CloudRecognitionEnableResult {
        invalidateTest()
        defer { invalidateTest() }
        guard await keys.hasKeys() else {
            await preferences.setEnabled(false)
            await didChange()
            return .needsKeys
        }
        guard CloudRecognitionConsent(await preferences.consentRecord()) == .granted else { return .needsConsent }
        await preferences.setEnabled(true)
        await didChange()
        return .enabled
    }

    /// Records the dialog's answer with today's date; agreeing turns the switch on when the keys are there.
    public func answerConsent(granted: Bool) async -> CloudRecognitionEnableResult {
        invalidateTest()
        defer { invalidateTest() }
        await preferences.setConsentRecord(CloudRecognitionConsentRecord(granted: granted, date: now(), includesCaptures: granted))
        if granted { return await requestEnable() }
        await didChange()
        return .needsConsent
    }

    public func disable() async {
        invalidateTest()
        defer { invalidateTest() }
        await preferences.setEnabled(false)
        await didChange()
    }

    public func saveKeys(apiKey: String, secretKey: String) async throws(CloudKeyError) {
        invalidateTest()
        // A Test started while the keychain was written read the old pair.
        defer { invalidateTest() }
        try await keys.save(CloudCredentials(apiKey: apiKey, secretKey: secretKey))
        await didChange()
    }

    /// Turns the switch off first, so a failed keychain removal still stops cloud use.
    public func removeKeys() async throws(CloudKeyError) {
        invalidateTest()
        defer { invalidateTest() }
        await preferences.setEnabled(false)
        await didChange()
        try await keys.remove()
        await didChange()
    }
}

/// How one Baidu Test ended at the provider (#1185, spec #1183): Baidu returned at least one word, the caller
/// cancelled, or anything else. #1186 splits `other` into its failure classes.
public enum BaiduRecognitionTestResult: Sendable, Equatable {
    case passed
    case cancelled
    case authenticationFailed, noPermission, quotaLimitReached, tooManyRequests, baiduUnreachable, offline
    case other
}

/// The Baidu test runner (spec #1183, seam 2): a fresh token with the given keys, then the built-in sample, never a
/// caller's image, to the standard OCR endpoint. The Baidu provider implements it; the settings model calls it only
/// when the switch is on, consent is granted and keys are saved.
public protocol BaiduRecognitionTestRunning: Sendable {
    func runTest(credentials: CloudCredentials) async -> BaiduRecognitionTestResult
}

/// What the 文字识别 result line shows (state 35 cases testing, ok, unknown, cloudoff).
public enum CloudRecognitionTestStatus: Sendable, Equatable {
    case testing
    case passed
    case authenticationFailed, noPermission, quotaLimitReached, tooManyRequests, baiduUnreachable, offline
    /// The switch is off or there is no consent: nothing was sent.
    case cloudOff
    /// 「测试未通过」: no guess at the cause.
    case undetermined
}
