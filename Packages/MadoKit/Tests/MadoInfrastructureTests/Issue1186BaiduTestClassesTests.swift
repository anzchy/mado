import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

private actor HTTP1186: HTTPTransport {
    var answers: [Result<HTTPResponse, URLError>]
    init(_ answers: [Result<HTTPResponse, URLError>]) { self.answers = answers }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        try answers.removeFirst().get()
    }
}

private func answer1186(_ body: String, status: Int = 200) -> Result<HTTPResponse, URLError> {
    .success(.init(statusCode: status, body: Data(body.utf8)))
}

private let token1186 = answer1186(#"{"access_token":"token","expires_in":3600}"#)
private let keys1186 = CloudCredentials(apiKey: "ak-secret", secretKey: "sk-secret")

struct Code1186: Sendable, CustomTestStringConvertible {
    let code: Int
    let result: BaiduRecognitionTestResult
    var testDescription: String { "error_code \(code)" }
}

@Test(.timeLimit(.minutes(2)), arguments: [
    Code1186(code: 6, result: .noPermission),
    Code1186(code: 17, result: .quotaLimitReached),
    Code1186(code: 18, result: .tooManyRequests),
    Code1186(code: 19, result: .quotaLimitReached),
    Code1186(code: 100, result: .authenticationFailed),
    Code1186(code: 110, result: .authenticationFailed),
    Code1186(code: 111, result: .authenticationFailed),
    Code1186(code: 282000, result: .other),
])
func issue1186TestErrorCodesAtBothStages(_ item: Code1186) async {
    for atToken in [true, false] {
        let failure = answer1186("{\"error_code\":\(item.code)}")
        let http = HTTP1186(atToken ? [failure] : [token1186, failure])
        let provider = BaiduTextRecognitionProvider(transport: http)
        #expect(await provider.runTest(credentials: keys1186) == item.result)
    }
}

@Test(.timeLimit(.minutes(2)), arguments: [
    "invalid_request", "invalid_client", "invalid_grant", "unauthorized_client", "unsupported_grant_type", "invalid_scope"
])
func issue1186OAuthClientErrorsAreAuthenticationFailures(_ name: String) async {
    let http = HTTP1186([answer1186("{\"error\":\"\(name)\"}", status: 401)])
    #expect(await BaiduTextRecognitionProvider(transport: http).runTest(credentials: keys1186) == .authenticationFailed)
}

struct Network1186: Sendable, CustomTestStringConvertible {
    let code: URLError.Code
    let result: BaiduRecognitionTestResult
    var testDescription: String { "URLError \(code.rawValue)" }
}

@Test(.timeLimit(.minutes(2)), arguments: [
    Network1186(code: .notConnectedToInternet, result: .offline),
    Network1186(code: .networkConnectionLost, result: .other),
    Network1186(code: .cannotConnectToHost, result: .baiduUnreachable),
    Network1186(code: .cannotFindHost, result: .baiduUnreachable),
    Network1186(code: .timedOut, result: .baiduUnreachable),
    Network1186(code: .dnsLookupFailed, result: .baiduUnreachable),
])
func issue1186TransportClassAtBothStages(_ item: Network1186) async {
    for atToken in [true, false] {
        let failure: Result<HTTPResponse, URLError> = .failure(URLError(item.code))
        let http = HTTP1186(atToken ? [failure] : [token1186, failure])
        #expect(await BaiduTextRecognitionProvider(transport: http).runTest(credentials: keys1186) == item.result)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1186UnclassifiableAnswersStayOther() async {
    for answers in [[answer1186("bad JSON")], [token1186, answer1186(#"{"words_result":[]}"#)]] {
        let http = HTTP1186(answers)
        #expect(await BaiduTextRecognitionProvider(transport: http).runTest(credentials: keys1186) == .other)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1186UnrecognisedOAuthErrorValueAt401IsAuthenticationFailed() async {
    let http = HTTP1186([answer1186(#"{"error":"future_client_error"}"#, status: 401)])
    #expect(await BaiduTextRecognitionProvider(transport: http).runTest(credentials: keys1186) == .authenticationFailed)
}

@Test(.timeLimit(.minutes(2)), arguments: [
    #"{"error":null}"#, #"{"error":42}"#, #"{"error":{}}"#, #"{"error":""}"#,
    #"{"error_code":"100"}"#, #"{"error_code":null}"#,
])
func issue1186MalformedTokenErrorValuesStayOther(_ body: String) async {
    let http = HTTP1186([answer1186(body, status: 401)])
    #expect(await BaiduTextRecognitionProvider(transport: http).runTest(credentials: keys1186) == .other)
}
