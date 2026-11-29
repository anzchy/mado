import Foundation
import Testing
@testable import MadoApplication

private final class SentCallbacks937F: @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: [@Sendable () -> Void] = []

    var count: Int { lock.lock(); defer { lock.unlock() }; return callbacks.count }
    func append(_ callback: @escaping @Sendable () -> Void) {
        lock.lock(); callbacks.append(callback); lock.unlock()
    }
    func fire(_ index: Int) {
        lock.lock(); let callback = callbacks[index]; lock.unlock()
        callback()
    }
}

private actor HeldReply937F: HTTPTransport {
    let callbacks = SentCallbacks937F()
    private var replies: [CheckedContinuation<HTTPResponse, Error>] = []

    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        try await send(request, to: destination, onStart: {}, onLoad: {}, onBodySent: {})
    }

    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void,
              onBodySent: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        try Task.checkCancellation()
        onLoad()
        callbacks.append(onBodySent)
        return try await withCheckedThrowingContinuation { replies.append($0) }
    }

    func finish(_ index: Int) { replies[index].resume(returning: goodReply869()) }
}

@MainActor private final class Clipboard937F: TableClipboardWriting {
    func writeTable(html: String, tabSeparated: String) -> Bool { true }
}

@MainActor private final class StateLog937F {
    weak var flow: RecogniseTableFlow?
    private(set) var states: [RecogniseTableState] = []
    func record() { if let flow { states.append(flow.state) } }
    var workingCount: Int { states.filter { if case .working = $0 { true } else { false } }.count }
}

@MainActor private func flow937F(_ transport: HeldReply937F, log: StateLog937F) -> RecogniseTableFlow {
    let flow = RecogniseTableFlow(settings: FakeTableSettings869(.default869), credentials: FakeTableKeys869(),
        transport: transport, clipboard: Clipboard937F(), recordConsent: { _ in }, report: { _ in },
        onChange: { log.record() })
    log.flow = flow
    return flow
}

@MainActor private func waitFor937F(_ condition: () -> Bool, until deadline: ContinuousClock.Instant) async -> Bool {
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for callback or state within 110 seconds")
    return false
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue937Fix1CancelRacingBodyProgressDropsQueuedSentState() async {
    let transport = HeldReply937F()
    let log = StateLog937F()
    let flow = flow937F(transport, log: log)
    let deadline = ContinuousClock.now.advanced(by: .seconds(110))
    let run = flow.start(image: { makePNG869(4, 3) })
    guard await waitFor937F({ transport.callbacks.count == 1 }, until: deadline) else { flow.close(); return }
    transport.callbacks.fire(0)
    // No actor suspension between firing and cancel: the MainActor hop must observe the cancelled run.
    flow.cancel()
    await transport.finish(0)
    await run.value
    await Task.yield()
    #expect(flow.state == .cancelled)
    #expect(log.workingCount == 0)
}

@MainActor @Test(.timeLimit(.minutes(2)))
func issue937Fix1LateBodyProgressCannotReplaceResultOrSecondRun() async {
    let transport = HeldReply937F()
    let log = StateLog937F()
    let flow = flow937F(transport, log: log)
    let deadline = ContinuousClock.now.advanced(by: .seconds(110))
    let first = flow.start(image: { makePNG869(4, 3) })
    guard await waitFor937F({ transport.callbacks.count == 1 }, until: deadline) else { flow.close(); return }
    await transport.finish(0)
    await first.value
    guard case .result = flow.state else { Issue.record("expected first result"); return }
    transport.callbacks.fire(0)
    await Task.yield()
    guard case .result = flow.state else { Issue.record("late callback replaced result"); return }
    #expect(log.workingCount == 0)

    let second = flow.start(image: { makePNG869(4, 3) })
    guard await waitFor937F({ transport.callbacks.count == 2 }, until: deadline) else { flow.close(); return }
    transport.callbacks.fire(0)
    await Task.yield()
    #expect(flow.state == .preparing(host: "api.deepseek.com"))
    #expect(log.workingCount == 0)
    transport.callbacks.fire(1)
    guard await waitFor937F({ flow.state == .working(host: "api.deepseek.com") }, until: deadline) else {
        await transport.finish(1)
        await second.value
        return
    }
    #expect(log.workingCount == 1)
    await transport.finish(1)
    await second.value
    guard case .result = flow.state else { Issue.record("expected second result"); return }
}
