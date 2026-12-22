import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import MadoApplication
@testable import MadoInfrastructure

// #1185 (spec #1183, seam 2): the Baidu provider's Test entry over a fake transport. A fresh token every time, the
// built-in sample to the standard endpoint, one word passes, anything else is "other" (#1186 splits it), and the
// diagnostic record keeps only bounded facts.

private actor RecordingHTTP: HTTPTransport {
    private(set) var requests: [URLRequest] = []
    private(set) var destinations: [HTTPDestination] = []
    private var responses: [Result<HTTPResponse, URLError>]
    init(_ responses: [Result<HTTPResponse, URLError>]) { self.responses = responses }
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        requests.append(request)
        destinations.append(destination)
        return try responses.removeFirst().get()
    }
}

private final class FailureLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CloudFailureDetail] = []
    func append(_ detail: CloudFailureDetail) { lock.lock(); items.append(detail); lock.unlock() }
    var details: [CloudFailureDetail] { lock.lock(); defer { lock.unlock() }; return items }
}

private func reply(_ text: String, status: Int = 200) -> Result<HTTPResponse, URLError> {
    .success(.init(statusCode: status, body: Data(text.utf8)))
}

private let keys = CloudCredentials(apiKey: "AK-1185-secret-api", secretKey: "SK-1185-secret-key")
private let cachedToken = reply(#"{"access_token":"CACHED-TOKEN","expires_in":3600}"#)
private let freshToken = reply(#"{"access_token":"FRESH-TOKEN","expires_in":3600}"#)
private let oneWord = reply(#"{"words_result":[{"words":"Mado"}],"words_result_num":1}"#)

private func userImage() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

/// The `image` form value of an OCR request, decoded back to bytes.
private func uploadedImage(_ request: URLRequest) throws -> Data {
    let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
    #expect(body.hasPrefix("image="))
    let encoded = try #require(String(body.dropFirst("image=".count)).removingPercentEncoding)
    return try #require(Data(base64Encoded: encoded))
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestRequestsAFreshTokenEvenWithAValidCachedOne() async throws {
    let http = RecordingHTTP([cachedToken, oneWord, freshToken, oneWord, oneWord])
    let provider = BaiduTextRecognitionProvider(transport: http)
    _ = try await provider.recognise(try userImage(), credentials: keys)
    #expect(await provider.runTest(credentials: keys) == .passed)
    // Recognition afterwards still uses its own valid cached token: Test neither reads nor replaces it.
    _ = try await provider.recognise(try userImage(), credentials: keys)
    let requests = await http.requests
    try #require(requests.count == 5)
    #expect(requests[2].url?.absoluteString == "https://aip.baidubce.com/oauth/2.0/token")
    let tokenBody = try #require(requests[2].httpBody.flatMap { String(data: $0, encoding: .utf8) })
    #expect(tokenBody.contains("grant_type=client_credentials"))
    #expect(tokenBody.contains("client_id=AK%2D1185%2Dsecret%2Dapi"))
    #expect(tokenBody.contains("client_secret=SK%2D1185%2Dsecret%2Dkey"))
    #expect(requests[3].url?.query == "access_token=FRESH-TOKEN")
    #expect(requests[4].url?.query == "access_token=CACHED-TOKEN")
    #expect(await http.destinations == Array(repeating: .baiduOCR, count: 5))
}

@Test(.timeLimit(.minutes(2)))
func issue1185TestUploadsTheBuiltInSampleToTheStandardEndpoint() async throws {
    let http = RecordingHTTP([freshToken, oneWord])
    let provider = BaiduTextRecognitionProvider(transport: http)
    #expect(await provider.runTest(credentials: keys) == .passed)
    let requests = await http.requests
    try #require(requests.count == 2)
    let ocr = requests[1]
    #expect(ocr.httpMethod == "POST")
    #expect(ocr.url?.scheme == "https" && ocr.url?.host == "aip.baidubce.com")
    #expect(ocr.url?.path == "/rest/2.0/ocr/v1/general_basic")
    #expect(ocr.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    let sent = try uploadedImage(ocr)
    #expect(sent == BaiduTextRecognitionSample.png)
    #expect(sent != (try userImage()))
    // A real, readable picture of plain ASCII words, drawn in code: a PNG of at least 400 × 120 pixels.
    #expect(BaiduTextRecognitionSample.text.allSatisfy { $0.isASCII })
    let source = try #require(CGImageSourceCreateWithData(sent as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width >= 400 && image.height >= 120)
    #expect(sent.count < 1024 * 1024)
}

@Test(.timeLimit(.minutes(2)), arguments: [
    #"{"words_result":[{"words":"Mado"}]}"#,
    #"{"words_result":[{"words":"Mado OCR Test 123"},{"words":"x"}],"words_result_num":2,"log_id":1}"#,
    #"{"words_result":[{"words":"M4d0 0CR"}]}"#,
])
func issue1185AnyRecognisedWordPasses(_ body: String) async throws {
    let log = FailureLog()
    let http = RecordingHTTP([freshToken, reply(body)])
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    #expect(await provider.runTest(credentials: keys) == .passed)
    #expect(log.details.isEmpty)
}

/// Every way Test can fail in this ticket, and the bounded detail it must log.
struct Issue1185Failure: CustomTestStringConvertible, Sendable {
    let name: String
    let responses: [Result<HTTPResponse, URLError>]
    let detail: CloudFailureDetail
    var testDescription: String { name }
}

private let secretServerText = "server-said-SK-1185-secret-key"

let issue1185Failures: [Issue1185Failure] = [
    .init(name: "no words", responses: [freshToken, reply(#"{"words_result":[],"words_result_num":0}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, reason: .noWordsResult)),
    .init(name: "blank words", responses: [freshToken, reply(#"{"words_result":[{"words":"  "}]}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, reason: .noWordsResult)),
    .init(name: "no words_result", responses: [freshToken, reply(#"{"log_id":1}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, reason: .noWordsResult)),
    .init(name: "unreadable OCR body", responses: [freshToken, reply("<html>\(secretServerText)</html>", status: 502)],
          detail: .init(stage: .recognition, httpStatus: 502, reason: .unreadableResponse)),
    .init(name: "OCR error_code 110", responses: [freshToken,
          reply(#"{"error_code":110,"error_msg":"\#(secretServerText)"}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, errorCode: 110, reason: .auth)),
    .init(name: "OCR error_code 6", responses: [freshToken, reply(#"{"error_code":6,"error_msg":"no permission"}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, errorCode: 6, reason: .permission)),
    .init(name: "OCR error_code 18", responses: [freshToken, reply(#"{"error_code":18,"error_msg":"qps"}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, errorCode: 18, reason: .quota)),
    .init(name: "OCR error_code 282000", responses: [freshToken, reply(#"{"error_code":282000,"error_msg":"x"}"#)],
          detail: .init(stage: .recognition, httpStatus: 200, errorCode: 282000, reason: .other)),
    .init(name: "token invalid_client", responses: [
          reply(#"{"error":"invalid_client","error_description":"\#(secretServerText)"}"#, status: 401)],
          detail: .init(stage: .token, httpStatus: 401, reason: .invalidClient)),
    .init(name: "token unreadable", responses: [reply("oops \(secretServerText)", status: 500)],
          detail: .init(stage: .token, httpStatus: 500, reason: .unreadableResponse)),
    .init(name: "token without access_token", responses: [reply(#"{"expires_in":3600}"#)],
          detail: .init(stage: .token, httpStatus: 200, reason: .noAccessToken)),
    .init(name: "offline at token", responses: [.failure(URLError(.notConnectedToInternet))],
          detail: .init(stage: .token, transportError: "URLError \(URLError.Code.notConnectedToInternet.rawValue)")),
    .init(name: "timeout at OCR", responses: [freshToken, .failure(URLError(.timedOut))],
          detail: .init(stage: .recognition, transportError: "URLError \(URLError.Code.timedOut.rawValue)")),
    .init(name: "OCR redirect", responses: [freshToken, reply("", status: 302)],
          detail: .init(stage: .recognition, transportError: "refused redirected")),
]

@Test(.timeLimit(.minutes(2)), arguments: issue1185Failures)
func issue1185AnyOtherAnswerIsOtherWithABoundedDiagnostic(_ failure: Issue1185Failure) async throws {
    let log = FailureLog()
    let http = RecordingHTTP(failure.responses)
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    let result: BaiduRecognitionTestResult = switch failure.name {
    case "OCR error_code 110", "token invalid_client": .authenticationFailed
    case "OCR error_code 6": .noPermission
    case "OCR error_code 18": .tooManyRequests
    case "offline at token": .offline
    case "timeout at OCR": .baiduUnreachable
    default: .other
    }
    #expect(await provider.runTest(credentials: keys) == result)
    #expect(await http.requests.count == failure.responses.count)
    // Fix r1 oL2: the same bounded detail, marked as a Test's.
    let detail = failure.detail
    #expect(log.details == [detail.forTest(result)])
    // Only stage, class, HTTP status and error_code (or a transport code): never keys, token, image or body.
    let line = try #require(log.details.first).logMessage
    let sample = BaiduTextRecognitionSample.png.base64EncodedString()
    for secret in [keys.apiKey, keys.secretKey, "FRESH-TOKEN", secretServerText, "error_msg", "no permission"] {
        #expect(!line.contains(secret), "\(failure.name): \(line)")
    }
    #expect(sample.isEmpty || !line.contains(String(sample.prefix(16))))
}

@Test(.timeLimit(.minutes(2)))
func issue1185CancelledTestSendsNothingAndReportsCancelled() async throws {
    let log = FailureLog()
    let http = RecordingHTTP([freshToken, oneWord])
    let provider = BaiduTextRecognitionProvider(transport: http, onFailure: { log.append($0) })
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await provider.runTest(credentials: keys)
    }
    #expect(await task.value == .cancelled)
    #expect(await http.requests.isEmpty)
    #expect(log.details.isEmpty)
}
