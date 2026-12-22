import Foundation

/// Why one Baidu attempt failed (#689b dev1, dev2): the stage, the HTTP status, Baidu's numeric error_code, a fixed
/// reason from `Reason`, or the transport error's code. It holds only these bounded facts: no text from the server
/// (Baidu's error_msg, the OAuth error_description), no keys, no access token, no image and no request URL.
public struct CloudFailureDetail: Sendable, Equatable {
    public enum Stage: String, Sendable { case token, recognition }
    /// What the attempt was for: recognising the user's image, or the Settings Test (#1185).
    public enum Purpose: String, Sendable { case recognition, test }
    /// The closed allowlist of reasons: Baidu's error_code bucket, an RFC 6749 token error name, or a local shape
    /// failure. Anything else Baidu sends becomes `other`.
    public enum Reason: String, Sendable, CaseIterable {
        case permission, quota, auth, other
        case invalidRequest = "invalid_request", invalidClient = "invalid_client", invalidGrant = "invalid_grant"
        case unauthorizedClient = "unauthorized_client", unsupportedGrantType = "unsupported_grant_type"
        case invalidScope = "invalid_scope"
        case unreadableResponse = "unreadable_response", noWordsResult = "no_words_result"
        case noAccessToken = "no_access_token"
    }
    public let stage: Stage
    public let httpStatus: Int?
    public let errorCode: Int?
    public let reason: Reason?
    public let transportError: String?
    public let purpose: Purpose

    public init(stage: Stage, httpStatus: Int? = nil, errorCode: Int? = nil, reason: Reason? = nil,
                transportError: String? = nil, purpose: Purpose = .recognition) {
        self.stage = stage; self.httpStatus = httpStatus; self.errorCode = errorCode; self.reason = reason
        self.transportError = transportError; self.purpose = purpose
    }

    /// The same facts, marked as the Settings Test's (fix r1 oL2), so its log line is told apart from recognition's.
    var forTest: CloudFailureDetail {
        CloudFailureDetail(stage: stage, httpStatus: httpStatus, errorCode: errorCode, reason: reason,
                           transportError: transportError, purpose: .test)
    }

    /// One public log line: `baidu stage=… http=… error_code=… reason=…` or `baidu stage=… transport=…`; a Test's
    /// line starts `baidu purpose=test`.
    public var logMessage: String {
        var parts = ["baidu"]
        if purpose == .test { parts.append("purpose=test") }
        parts.append("stage=\(stage.rawValue)")
        if let httpStatus { parts.append("http=\(httpStatus)") }
        if let errorCode { parts.append("error_code=\(errorCode)") }
        if let reason { parts.append("reason=\(reason.rawValue)") }
        if let transportError { parts.append("transport=\(transportError)") }
        return parts.joined(separator: " ")
    }
}
