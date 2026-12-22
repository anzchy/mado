import Foundation

/// How one Baidu Test ended at the provider (#1185, spec #1183): Baidu returned at least one word, the caller
/// cancelled, or anything else. #1186 splits `other` into its failure classes.
public enum BaiduRecognitionTestResult: Sendable, Equatable {
    case passed
    case cancelled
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
    /// The switch is off or there is no consent: nothing was sent.
    case cloudOff
    /// 「测试未通过」: no guess at the cause.
    case undetermined
}
