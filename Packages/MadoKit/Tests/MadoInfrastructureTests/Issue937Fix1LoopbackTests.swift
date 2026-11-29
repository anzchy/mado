import Foundation
import Testing
import MadoApplication
@testable import MadoInfrastructure

/// This protocol class declines every request, so URLSession uses its real HTTPS stack and task delegate.
private final class LoopbackMarker937: URLProtocol, LoopbackTrustTestMarker937, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { false }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Issue.record("loopback marker intercepted a request") }
    override func stopLoading() {}
}

private final class ServerLines937: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = ""
    private var lines: [String] = []
    private var ended = false

    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        partial += String(decoding: data, as: UTF8.self)
        while let newline = partial.firstIndex(of: "\n") {
            lines.append(String(partial[..<newline]))
            partial.removeSubrange(...newline)
        }
    }

    func finish() { lock.lock(); ended = true; lock.unlock() }

    func first(prefix: String) -> (line: String?, ended: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (lines.first { $0.hasPrefix(prefix) }, ended)
    }
}

/// Lets the real URLSession delegate observe a POST before surfacing a chosen URL error to the service.
private struct ErrorAfterPOST946: HTTPTransport {
    let base: URLSessionHTTPTransport
    let code: URLError.Code

    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        _ = try await base.send(request, to: destination)
        throw URLError(code)
    }

    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void,
              onBodySent: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        _ = try await base.send(request, to: destination, onStart: onStart, onLoad: onLoad,
                                onBodySent: onBodySent)
        throw URLError(code)
    }
}

private final class CapturedError946: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URLError.Code?
    func record(_ error: Error) { lock.lock(); value = (error as? URLError)?.code; lock.unlock() }
    var code: URLError.Code? { lock.lock(); defer { lock.unlock() }; return value }
}

private struct ErrorCaptureTransport946: HTTPTransport {
    let base: URLSessionHTTPTransport
    let captured: CapturedError946

    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        do { return try await base.send(request, to: destination) }
        catch { captured.record(error); throw error }
    }

    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void,
              onBodySent: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        do { return try await base.send(request, to: destination, onStart: onStart, onLoad: onLoad,
                                        onBodySent: onBodySent) }
        catch { captured.record(error); throw error }
    }
}

@MainActor private final class LoopbackServer937 {
    let deadline = ContinuousClock.now.advanced(by: .seconds(110))
    private let directory: URL
    private let process: Process
    private let input: Pipe
    private let output: Pipe
    private let lines = ServerLines937()

    init(dropAfterBytes: Int? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mado-i937-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let certificate = directory.appendingPathComponent("cert.pem")
        let key = directory.appendingPathComponent("key.pem")
        let openssl = Process()
        openssl.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        openssl.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                             "-subj", "/CN=127.0.0.1", "-keyout", key.path, "-out", certificate.path]
        openssl.standardOutput = FileHandle.nullDevice
        openssl.standardError = FileHandle.nullDevice
        try openssl.run()
        openssl.waitUntilExit()
        guard openssl.terminationStatus == 0 else { throw URLError(.cannotCreateFile) }

        let script = """
        import socket, ssl, struct, sys
        from http.server import BaseHTTPRequestHandler, HTTPServer
        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                count = int(self.headers.get('Content-Length', '0'))
                drop = int(sys.argv[3])
                body = self.rfile.read(min(count, drop)) if drop else self.rfile.read(count)
                print('body:' + str(len(body)), flush=True)
                sys.stdin.buffer.readline()
                if drop:
                    self.connection.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack('ii', 1, 0))
                    return
                self.send_response(200)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{}')
            def log_message(self, *args): pass
        server = HTTPServer(('127.0.0.1', 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(sys.argv[1], sys.argv[2])
        server.socket = context.wrap_socket(server.socket, server_side=True)
        print('port:' + str(server.server_port), flush=True)
        server.handle_request()
        """
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-u", "-c", script, certificate.path, key.path, String(dropAfterBytes ?? 0)]
        input = Pipe()
        output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let lines = self.lines
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { lines.finish() } else { lines.append(data) }
        }
        try process.run()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: directory)
    }

    func waitLine(prefix: String) async -> String? {
        while ContinuousClock.now < deadline {
            let result = lines.first(prefix: prefix)
            if let line = result.line { return line }
            if result.ended { return nil }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    func releaseReply() { input.fileHandleForWriting.write(Data("go\n".utf8)) }
}

@MainActor private final class Clipboard937Loopback: TableClipboardWriting {
    func writeTable(html: String, tabSeparated: String) -> Bool { true }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue937Fix1RealPOSTProgressReachesWorkingFlow() async throws {
    let server = try LoopbackServer937()
    guard let line = await server.waitLine(prefix: "port:"),
          let port = Int(line.dropFirst(5)) else { Issue.record("local HTTPS server did not start"); return }
    let endpoint = TableRecognitionEndpoint(preset: .custom, baseURL: "https://127.0.0.1:\(port)", model: "fixture")
    let settings = Settings890(endpoint: endpoint, consentHost: "127.0.0.1")
    let transport = URLSessionHTTPTransport(timeout: 5, protocolClasses: [LoopbackMarker937.self])
    let flow = RecogniseTableFlow(settings: settings, credentials: Keys890(), transport: transport,
                                  clipboard: Clipboard937Loopback(), recordConsent: { _ in }, report: { _ in })
    let image = try png890(width: 3, height: 2)
    let run = flow.start(image: { image })
    let bodyLine = await server.waitLine(prefix: "body:")
    #expect(bodyLine != nil, "the local server must receive the real POST body")
    let working = await waitForWorking937(flow, until: server.deadline)
    #expect(working, "the per-task URLSession delegate must deliver body progress into the flow")
    if bodyLine != nil { server.releaseReply() }
    await run.value
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue937Fix1UnmarkedLocalCertificateUsesDefaultTrust() async throws {
    let server = try LoopbackServer937()
    guard let line = await server.waitLine(prefix: "port:"),
          let port = Int(line.dropFirst(5)) else { Issue.record("local HTTPS server did not start"); return }
    let endpoint = TableRecognitionEndpoint(preset: .custom, baseURL: "https://127.0.0.1:\(port)", model: "fixture")
    let settings = Settings890(endpoint: endpoint, consentHost: "127.0.0.1")
    let transport = URLSessionHTTPTransport(timeout: 5, protocolClasses: [])
    let service = TableRecognitionService(settings: settings, credentials: Keys890(), transport: transport)
    let image = try png890(width: 3, height: 2)
    #expect(await service.recognise(image) == .failed(.addressUnreachable))
    #expect(await server.waitLine(prefix: "body:") == nil,
            "default trust must reject the test certificate before POST")
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue946OfflineCodesAfterObservedPOSTUsePartlySentWording() async throws {
    let image = try png890(width: 3, height: 2)
    for code in [URLError.Code.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff] {
        let server = try LoopbackServer937()
        guard let line = await server.waitLine(prefix: "port:"),
              let port = Int(line.dropFirst(5)) else { Issue.record("local HTTPS server did not start"); return }
        let endpoint = TableRecognitionEndpoint(preset: .custom, baseURL: "https://127.0.0.1:\(port)", model: "fixture")
        let settings = Settings890(endpoint: endpoint, consentHost: "127.0.0.1")
        let base = URLSessionHTTPTransport(timeout: 5, protocolClasses: [LoopbackMarker937.self])
        let service = TableRecognitionService(settings: settings, credentials: Keys890(),
                                              transport: ErrorAfterPOST946(base: base, code: code))
        let reports = BodyReports946()
        let run = Task { await service.recognise(image, willSend: {}, loading: { reports.record() }) }
        let bodyLine = await server.waitLine(prefix: "body:")
        #expect(bodyLine != nil, "\(code.rawValue): the POST body must reach the server")
        if bodyLine != nil { server.releaseReply() }
        let result = await run.value
        #expect(reports.total > 0, "\(code.rawValue): URLSession must report positive body progress")
        #expect(result == .failed(.offlineAfterStart), "\(code.rawValue): observed bytes select partly-sent")
    }
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue946Fix1RealPOSTDroppedMidBodyKeepsPartlySentWording() async throws {
    let server = try LoopbackServer937(dropAfterBytes: 1024)
    guard let line = await server.waitLine(prefix: "port:"),
          let port = Int(line.dropFirst(5)) else { Issue.record("local HTTPS server did not start"); return }
    let endpoint = TableRecognitionEndpoint(preset: .custom, baseURL: "https://127.0.0.1:\(port)", model: "fixture")
    let settings = Settings890(endpoint: endpoint, consentHost: "127.0.0.1")
    let transport = URLSessionHTTPTransport(timeout: 5, protocolClasses: [LoopbackMarker937.self])
    let captured = CapturedError946()
    let service = TableRecognitionService(settings: settings, credentials: Keys890(),
                                          transport: ErrorCaptureTransport946(base: transport, captured: captured))
    var image = try png890(width: 3, height: 2)
    image.append(Data(repeating: 0x5A, count: 4 * 1024 * 1024))
    let reports = BodyReports946()
    let run = Task { await service.recognise(image, willSend: {}, loading: { reports.record() }) }
    #expect(await server.waitLine(prefix: "body:") == "body:1024")
    while reports.total == 0 && ContinuousClock.now < server.deadline { try? await Task.sleep(for: .milliseconds(10)) }
    #expect(reports.total > 0, "the real URLSession delegate reported bytes before the server dropped mid-body")
    server.releaseReply()
    #expect(await run.value == .failed(.offlineAfterStart))
    #expect(captured.code == .networkConnectionLost)
}

private final class BodyReports946: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@MainActor private func waitForWorking937(_ flow: RecogniseTableFlow,
                                          until deadline: ContinuousClock.Instant) async -> Bool {
    while ContinuousClock.now < deadline {
        if case .working = flow.state { return true }
        if !flow.isBusy { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}
