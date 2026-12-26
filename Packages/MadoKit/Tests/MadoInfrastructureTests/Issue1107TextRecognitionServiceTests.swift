import Foundation
import Testing
@testable import MadoInfrastructure
import MadoApplication

// #1107: the fresh-process service's wire, its one-request-per-process host, and the client's exchange and gate. The
// built service itself is proven in AppTests/Issue1107HostedFreshServiceTests.swift.

private let lines = [
    TextRecognitionLine(text: "第一行 first", box: CGRect(x: 0.1 + 0.2, y: 1.0 / 3.0, width: 0.123456789012345, height: 5e-324),
                        characterBoxes: (0..<10).map { CGRect(x: Double($0) / 7, y: 0.25, width: 1.0 / 7, height: 0.05) }),
    TextRecognitionLine(text: "second", box: CGRect(x: -0.0, y: 0.999999999999, width: 0.5, height: 0.04)),
    TextRecognitionLine(text: "", box: .zero, characterBoxes: []),
]

private func same(_ a: [TextRecognitionLine], _ b: [TextRecognitionLine]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy {
        $0.text == $1.text && $0.box == $1.box && $0.characterBoxes == $1.characterBoxes
            && $0.box.origin.x.bitPattern == $1.box.origin.x.bitPattern
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var begins: [(Int32, Bool)] = []
    private var datas: [Data] = []
    func begin(_ pid: Int32, _ ok: Bool) { lock.lock(); begins.append((pid, ok)); lock.unlock() }
    func reply(_ data: Data) { lock.lock(); datas.append(data); lock.unlock() }
    var allBegins: [(Int32, Bool)] { lock.lock(); defer { lock.unlock() }; return begins }
    var allReplies: [TextRecognitionServiceReply?] {
        lock.lock(); defer { lock.unlock() }; return datas.map(TextRecognitionServiceReply.decode)
    }
}

private func wait(until condition: () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
}

// MARK: Wire

@Test func issue1107WireKeepsLinesOrderAndExactBoxes() throws {
    let data = TextRecognitionServiceReply.lines(lines).encoded()
    guard case .lines(let decoded) = try #require(TextRecognitionServiceReply.decode(data)) else {
        Issue.record("expected lines"); return
    }
    #expect(same(decoded, lines))
    #expect(decoded.map(\.text) == ["第一行 first", "second", ""])
    #expect(decoded[0].characterBoxes.count == 10)
}

@Test(arguments: [TextRecognitionError.invalidImage, .cancelled,
                  .recognitionFailed(domain: "com.apple.TextRecognition", code: 13)])
func issue1107WireKeepsFailures(error: TextRecognitionError) throws {
    guard case .failed(let decoded) = try #require(TextRecognitionServiceReply.decode(TextRecognitionServiceReply.failed(error).encoded())) else {
        Issue.record("expected a failure"); return
    }
    #expect(decoded == error)
}

@Test func issue1107WireKeepsRejectedAndRefusesGarbage() throws {
    guard case .rejected = try #require(TextRecognitionServiceReply.decode(TextRecognitionServiceReply.rejected.encoded())) else {
        Issue.record("expected rejected"); return
    }
    #expect(TextRecognitionServiceReply.decode(Data()) == nil)
    #expect(TextRecognitionServiceReply.decode(Data("not a reply".utf8)) == nil)
    #expect(TextRecognitionServiceReply.lines([]).encoded() != TextRecognitionServiceReply.rejected.encoded())
}

// MARK: Host

@Test(.timeLimit(.minutes(1)))
func issue1107HostAcceptsOneRequestPerProcess() async throws {
    let seen = Log(), exits = Log(), replies = Replies()
    let host = TextRecognitionServiceHost(processID: 4242, recognise: { data throws(TextRecognitionError) in
        seen.add(String(decoding: data, as: UTF8.self))
        return lines
    }, exit: { exits.add("exit") })
    let first = host.makeSession(), second = host.makeSession()
    first.begin { replies.begin($0, $1) }
    second.begin { replies.begin($0, $1) }
    first.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.map(\.0) == [4242, 4242, 4242])
    #expect(replies.allBegins.map(\.1) == [true, false, false], "only the first begin of the process is accepted")

    second.recognise(Data("other".utf8)) { replies.reply($0) }
    first.recognise(Data("image".utf8)) { replies.reply($0) }
    first.recognise(Data("again".utf8)) { replies.reply($0) }
    await wait { replies.allReplies.count == 3 }
    #expect(seen.all == ["image"], "only the claiming session's first image is recognised")
    let kinds = replies.allReplies.map { reply -> String in
        switch reply {
        case .lines(let decoded)?: same(decoded, lines) ? "lines" : "wrong lines"
        case .rejected?: "rejected"
        case .failed?: "failed"
        case nil: "undecodable"
        }
    }
    #expect(kinds.sorted() == ["lines", "rejected", "rejected"])
    #expect(exits.all.isEmpty)
}

@Test(.timeLimit(.minutes(1)))
func issue1107HostRecognisesWithoutBlockingAndFinishEndsTheProcess() async throws {
    let exits = Log(), replies = Replies(), entered = Log()
    let host = TextRecognitionServiceHost(processID: 7, recognise: { _ throws(TextRecognitionError) in
        entered.add("in")
        try? await Task.sleep(for: .seconds(30))
        throw .recognitionFailed(domain: "late", code: 1)
    }, exit: { exits.add("exit") })
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    session.recognise(Data("image".utf8)) { replies.reply($0) }
    await wait { entered.all == ["in"] }
    session.finish()
    #expect(exits.all == ["exit"], "finish ends the process while a recognition is still running")
}

@Test(.timeLimit(.minutes(1)))
func issue1107HostReportsTheRecognitionError() async throws {
    let replies = Replies()
    let host = TextRecognitionServiceHost(processID: 7, recognise: { _ throws(TextRecognitionError) in
        throw .recognitionFailed(domain: "com.apple.TextRecognition", code: 13)
    }, exit: {})
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    session.recognise(Data("image".utf8)) { replies.reply($0) }
    await wait { replies.allReplies.count == 1 }
    guard case .failed(let error)? = replies.allReplies.first else { Issue.record("expected a failure"); return }
    #expect(error == .recognitionFailed(domain: "com.apple.TextRecognition", code: 13))
}

@Test func issue1107OnlyTheClaimingConnectionsEndEndsTheProcess() {
    let exits = Log()
    let host = TextRecognitionServiceHost(processID: 7, recognise: { _ throws(TextRecognitionError) in [] },
                                          exit: { exits.add("exit") })
    let unused = host.makeSession()
    unused.connectionEnded()
    #expect(exits.all.isEmpty, "a connection that never claimed the process leaves it running")
    let first = host.makeSession(), rejected = host.makeSession()
    first.begin { _, _ in }
    rejected.begin { _, _ in }
    rejected.connectionEnded()
    #expect(exits.all.isEmpty, "a rejected connection's end leaves the claiming request running")
    first.connectionEnded()
    #expect(exits.all == ["exit"])
}

// MARK: Exchange

private func outcome(_ events: [FreshProcessExchange.Event]) -> Result<FreshProcessAnswer, FreshProcessFailure>? {
    let exchange = FreshProcessExchange()
    for event in events { exchange.handle(event) }
    return exchange.outcome
}

private func failure(_ result: Result<FreshProcessAnswer, FreshProcessFailure>?) -> FreshProcessFailure? {
    if case .failure(let failure)? = result { return failure }
    return nil
}

@Test func issue1107ExchangeMapsEveryEnding() throws {
    let reply = TextRecognitionServiceReply.lines(lines).encoded()
    guard case .success(let answer)? = outcome([.accepted(99), .reply(reply)]) else { Issue.record("expected lines"); return }
    #expect(answer.processID == 99)
    #expect(same(answer.lines, lines))

    let cases: [([FreshProcessExchange.Event], FreshProcessFailure)] = [
        ([.rejected], .init(stage: .connect, reason: .rejected)),
        ([.invalidated], .init(stage: .connect, reason: .unavailable)),
        ([.interrupted], .init(stage: .connect, reason: .unavailable)),
        ([.cancelled], .init(stage: .connect, reason: .cancelled)),
        ([.accepted(1), .interrupted], .init(stage: .recognise, reason: .interrupted)),
        ([.accepted(1), .invalidated], .init(stage: .recognise, reason: .interrupted)),
        ([.accepted(1), .cancelled], .init(stage: .recognise, reason: .cancelled)),
        ([.accepted(1), .reply(Data("x".utf8))], .init(stage: .reply, reason: .undecodable)),
        ([.accepted(1), .reply(TextRecognitionServiceReply.rejected.encoded())], .init(stage: .connect, reason: .rejected)),
        ([.accepted(1), .reply(TextRecognitionServiceReply.failed(.invalidImage).encoded())],
         .init(stage: .recognise, reason: .invalidImage)),
        ([.accepted(1), .reply(TextRecognitionServiceReply.failed(.cancelled).encoded())],
         .init(stage: .recognise, reason: .cancelled)),
        ([.accepted(1), .reply(TextRecognitionServiceReply.failed(.recognitionFailed(domain: "d", code: 2)).encoded())],
         .init(stage: .recognise, reason: .recognitionFailed(domain: "d", code: 2))),
    ]
    for (events, expected) in cases {
        #expect(failure(outcome(events)) == expected, "\(events)")
    }
}

@Test func issue1107ExchangeKeepsTheFirstOutcome() {
    let reply = TextRecognitionServiceReply.lines(lines).encoded()
    if case .success? = outcome([.accepted(1), .reply(reply), .interrupted, .cancelled]) {} else {
        Issue.record("a later interruption or cancellation must not replace the answer")
    }
    #expect(failure(outcome([.accepted(1), .interrupted, .reply(reply)])) == .init(stage: .recognise, reason: .interrupted))
    #expect(failure(outcome([.cancelled, .accepted(1), .reply(reply)])) == .init(stage: .connect, reason: .cancelled))
}

@Test func issue1107ExchangeFinishesOnlyALiveClaimedProcess() {
    let notStarted = FreshProcessExchange()
    #expect(notStarted.needsFinish == false)
    let rejected = FreshProcessExchange(); rejected.handle(.rejected)
    #expect(rejected.needsFinish == false)
    let running = FreshProcessExchange(); running.handle(.accepted(1))
    #expect(running.needsFinish == true)
    let answered = FreshProcessExchange(); answered.handle(.accepted(1))
    answered.handle(.reply(TextRecognitionServiceReply.lines([]).encoded()))
    #expect(answered.needsFinish == true, "the process that answered still has to end")
    let cancelled = FreshProcessExchange(); cancelled.handle(.accepted(1)); cancelled.handle(.cancelled)
    #expect(cancelled.needsFinish == true, "a cancelled request still ends its process")
    let crashed = FreshProcessExchange(); crashed.handle(.accepted(1)); crashed.handle(.interrupted)
    #expect(crashed.needsFinish == false)
}

@Test(.timeLimit(.minutes(1)))
func issue1107ExchangeWaitsForTheProcessEndWithALimit() async {
    let ended = FreshProcessExchange(); ended.handle(.accepted(1))
    async let seen = ended.waitForProcessEnd(timeout: .seconds(20))
    try? await Task.sleep(for: .milliseconds(50))
    ended.handle(.interrupted)
    #expect(await seen == true)

    let silent = FreshProcessExchange(); silent.handle(.accepted(1))
    let clock = ContinuousClock(), start = clock.now
    #expect(await silent.waitForProcessEnd(timeout: .milliseconds(100)) == false)
    #expect(clock.now - start < .seconds(5))

    let already = FreshProcessExchange(); already.handle(.accepted(1)); already.handle(.invalidated)
    #expect(await already.waitForProcessEnd(timeout: .seconds(20)) == true)
}

@Test(.timeLimit(.minutes(1)))
func issue1107ExchangeAwaitsTheOutcomeAfterStarting() async {
    let exchange = FreshProcessExchange(), started = Log()
    let reply = TextRecognitionServiceReply.lines(lines).encoded()
    let result = await exchange.awaitOutcome {
        started.add("start")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            exchange.handle(.accepted(5)); exchange.handle(.reply(reply))
        }
    }
    #expect(started.all == ["start"])
    guard case .success(let answer) = result else { Issue.record("expected the answer"); return }
    #expect(answer.processID == 5)

    let early = FreshProcessExchange()
    early.handle(.cancelled)
    #expect(failure(await early.awaitOutcome {}) == .init(stage: .connect, reason: .cancelled))
}

// MARK: Gate

@Test(.timeLimit(.minutes(1)))
func issue1107GateRunsOneRequestAtATime() async {
    let gate = FreshProcessGate(), order = Log()
    #expect(await gate.acquire())
    let second = Task { () -> Bool in
        let taken = await gate.acquire()
        order.add("second")
        return taken
    }
    try? await Task.sleep(for: .milliseconds(100))
    order.add("first-release")
    gate.release()
    #expect(await second.value)
    #expect(order.all == ["first-release", "second"])
    gate.release()

    #expect(await gate.acquire())
    let cancelled = Task { await gate.acquire() }
    try? await Task.sleep(for: .milliseconds(50))
    cancelled.cancel()
    #expect(await cancelled.value == false, "cancelled while waiting: not taken")
    gate.release()
    #expect(await gate.acquire(), "a cancelled waiter does not keep the gate")
    gate.release()

    #expect(FreshProcessGate.shared(for: "a") === FreshProcessGate.shared(for: "a"))
    #expect(FreshProcessGate.shared(for: "a") !== FreshProcessGate.shared(for: "b"))
}

// MARK: Client

@Test(.timeLimit(.minutes(1)))
func issue1107MissingServiceFailsAtConnectQuickly() async {
    let client = XPCFreshProcessTextRecognition(serviceName: "io.github.anzchy.mado.no-such-service-1107")
    let clock = ContinuousClock(), start = clock.now
    do throws(FreshProcessFailure) {
        _ = try await client.request(Data("image".utf8))
        Issue.record("a missing service must not answer")
    } catch {
        #expect(error == FreshProcessFailure(stage: .connect, reason: .unavailable))
    }
    #expect(clock.now - start < .seconds(10))
    #expect(XPCFreshProcessTextRecognition().serviceName == "io.github.anzchy.mado.text-recognition")
}
