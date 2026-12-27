import Foundation
import Testing
@testable import MadoInfrastructure
import MadoApplication

// #1107 (ADR-0024): the service's wire; its host, which stays alive, serves requests one after another or at once, takes
// no more after its recogniser failed and ends after a minute idle; and the client, against a real in-process XPC
// listener that stands in for launchd. The built service is proven by a harness outside the repository (ADR-0024).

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
    private var begins: [(Int32, UInt64)] = []
    private var datas: [Data] = []
    func begin(_ pid: Int32, _ token: UInt64) { lock.lock(); begins.append((pid, token)); lock.unlock() }
    func reply(_ data: Data) { lock.lock(); datas.append(data); lock.unlock() }
    var allBegins: [(Int32, UInt64)] { lock.lock(); defer { lock.unlock() }; return begins }
    var allReplies: [TextRecognitionServiceReply?] {
        lock.lock(); defer { lock.unlock() }; return datas.map(TextRecognitionServiceReply.decode)
    }
}

/// The test's time limit cancels this task. Return then so polling cannot spin on a cancelled sleep.
private func wait(until condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
    while !condition() {
        if Task.isCancelled {
            Issue.record("cancelled while waiting for test event", sourceLocation: sourceLocation)
            return false
        }
        do { try await Task.sleep(for: .milliseconds(5)) }
        catch {
            Issue.record("cancelled while waiting for test event", sourceLocation: sourceLocation)
            return false
        }
    }
    return true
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

private final class Scheduled: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(delay: Duration, action: @Sendable () -> Void)] = []
    func add(_ delay: Duration, _ action: @escaping @Sendable () -> Void) {
        lock.lock(); items.append((delay, action)); lock.unlock()
    }
    var delays: [Duration] { lock.lock(); defer { lock.unlock() }; return items.map(\.delay) }
    func fire(_ index: Int, sourceLocation: SourceLocation = #_sourceLocation) {
        lock.lock()
        let action = index < items.count ? items[index].action : nil
        lock.unlock()
        guard let action else {
            Issue.record("nothing scheduled at \(index)", sourceLocation: sourceLocation)
            return
        }
        action()
    }
    func fireAll(after delay: Duration) {
        lock.lock(); let actions = items.filter { $0.delay == delay }.map(\.action); lock.unlock()
        for action in actions { action() }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Opens once; everyone waiting, and everyone who comes later, goes on.
private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen { lock.unlock(); continuation.resume(); return }
            waiting.append(continuation)
            lock.unlock()
        }
    }
    func open() {
        lock.lock(); isOpen = true; let all = waiting; waiting = []; lock.unlock()
        for continuation in all { continuation.resume() }
    }
}

private func kinds(_ replies: [TextRecognitionServiceReply?]) -> [String] {
    replies.map { reply -> String in
        switch reply {
        case .lines(let decoded)?: same(decoded, lines) ? "lines" : "wrong lines"
        case .rejected?: "rejected"
        case .failed(let error)?: "failed \(error)"
        case nil: "undecodable"
        }
    }
}

private let purged = TextRecognitionError.recognitionFailed(domain: "com.apple.TextRecognition", code: 13)

private struct FailingInProcess: OnDeviceTextRecognitionProviding {
    func recognise(_ image: Data) async throws(TextRecognitionError) -> String { throw purged }
    func recogniseLines(_ image: Data) async throws(TextRecognitionError) -> [TextRecognitionLine] { throw purged }
}

private struct FixedFreshProcess: FreshProcessTextRecognising {
    func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] { lines }
}

@Test(.timeLimit(.minutes(2)))
func issue1107AppRecoveryCompositionRetriesInTheSuppliedFreshProcess() async throws {
    let retry = OnDeviceTextRecognitionProvider.recoveringInFreshProcess(inProcess: FailingInProcess(),
                                                                        freshProcess: FixedFreshProcess())
    #expect(same(try await retry.recogniseLines(Data("image".utf8)), lines))

    // The App's no-argument composition still chooses the real in-process recogniser.
    let appRetry = OnDeviceTextRecognitionProvider.recoveringInFreshProcess()
    do throws(TextRecognitionError) {
        _ = try await appRetry.recogniseLines(Data("not an image".utf8))
        Issue.record("invalid image must be refused before a service retry")
    } catch {
        #expect(error == .invalidImage)
    }
}

private func fixture(_ name: String) throws -> Data {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("TestAssets/TextRecognition/\(name)"))
}

@Test(.timeLimit(.minutes(2)))
func issue1107BundledHostRecognisesAFixtureAndRejectsItsDebugFailureImage() async throws {
    let exits = Log(), replies = Replies()
    let bad = Data("purged".utf8)
    let host = TextRecognitionServiceHost.bundled(failingImage: bad, exit: { exits.add("exit") })
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    let token = try #require(replies.allBegins.first?.1)
    #expect(token != 0)
    session.recognise(token, image: bad) { replies.reply($0) }
    guard await wait(until: { !replies.allReplies.isEmpty }) else { return }
    guard case .failed(let failure)? = replies.allReplies.first else {
        Issue.record("expected injected recognition failure"); return
    }
    #expect(failure == .recognitionFailed(domain: "io.github.anzchy.mado.test", code: 1107))
    session.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.last?.1 == 0)

    let good = TextRecognitionServiceHost.bundled(exit: { exits.add("good exit") })
    let goodSession = good.makeSession(), goodReplies = Replies()
    goodSession.begin { goodReplies.begin($0, $1) }
    let goodToken = try #require(goodReplies.allBegins.first?.1)
    goodSession.recognise(goodToken, image: try fixture("mixed.png")) { goodReplies.reply($0) }
    guard await wait(until: { !goodReplies.allReplies.isEmpty }) else { return }
    guard case .lines(let decoded)? = goodReplies.allReplies.first else {
        Issue.record("expected real Vision lines"); return
    }
    #expect(decoded.contains { $0.text.contains("Hello Mado") })
    guard await wait(until: { exits.all.contains("exit") }) else { return }
    #expect(exits.all == ["exit"], "the failed host ends after its answer")
}

private func makeHost(_ scheduled: Scheduled, _ exits: Log,
                      recognise: @escaping TextRecognitionServiceHost.Recognise = { _ throws(TextRecognitionError) in lines })
    -> TextRecognitionServiceHost {
    TextRecognitionServiceHost(processID: 7, recognise: recognise, schedule: { scheduled.add($0, $1) },
                               exit: { exits.add("exit") })
}

@Test(.timeLimit(.minutes(2)))
func issue1107ListenerInvalidationReleasesAnUnsentToken() async throws {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits)
    let listener = NSXPCListener.anonymous()
    listener.delegate = host
    listener.resume()
    defer { listener.invalidate() }
    let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    connection.remoteObjectInterface = TextRecognitionServiceInterface.make()
    connection.resume()
    guard let service = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? TextRecognitionServiceXPC else {
        Issue.record("expected service proxy"); return
    }
    service.begin { replies.begin($0, $1) }
    guard await wait(until: { !replies.allBegins.isEmpty }) else { connection.invalidate(); return }
    #expect(replies.allBegins.first?.1 != 0)
    connection.invalidate()
    guard await wait(until: { scheduled.delays.count >= 2 }) else { return }
    #expect(scheduled.delays == [.seconds(60), .seconds(60)], "connection end released the token")
    scheduled.fireAll(after: .seconds(60))
    #expect(exits.all == ["exit"])
}

private final class CapturedHostDelegate: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let host: TextRecognitionServiceHost
    private let lock = NSLock()
    private var accepted: NSXPCConnection?
    init(_ host: TextRecognitionServiceHost) { self.host = host }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let result = host.listener(listener, shouldAcceptNewConnection: connection)
        lock.lock(); accepted = connection; lock.unlock()
        return result
    }
    func interrupt() {
        lock.lock(); let handler = accepted?.interruptionHandler; lock.unlock()
        handler?()
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1107ListenerInterruptionReleasesAnUnsentToken() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let delegate = CapturedHostDelegate(makeHost(scheduled, exits))
    let listener = NSXPCListener.anonymous()
    listener.delegate = delegate
    listener.resume()
    defer { listener.invalidate() }
    let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    connection.remoteObjectInterface = TextRecognitionServiceInterface.make()
    connection.resume()
    defer { connection.invalidate() }
    guard let service = connection.remoteObjectProxyWithErrorHandler({ _ in }) as? TextRecognitionServiceXPC else {
        Issue.record("expected service proxy"); return
    }
    service.begin { replies.begin($0, $1) }
    guard await wait(until: { !replies.allBegins.isEmpty }) else { return }
    #expect(replies.allBegins.first?.1 != 0)
    delegate.interrupt()
    guard await wait(until: { scheduled.delays.count >= 2 }) else { return }
    #expect(scheduled.delays == [.seconds(60), .seconds(60)])
    scheduled.fireAll(after: .seconds(60))
    #expect(exits.all == ["exit"])
}

@Test(.timeLimit(.minutes(2)))
func issue1107HostServesRequestsOneAfterAnotherAndAtOnce() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies(), inside = Counter(), gate = Latch()
    defer { gate.open() }
    let host = makeHost(scheduled, exits) { _ throws(TextRecognitionError) in
        inside.add()
        await gate.wait()
        return lines
    }
    let a = host.makeSession(), b = host.makeSession()
    a.begin { replies.begin($0, $1) }
    b.begin { replies.begin($0, $1) }
    let tokens = replies.allBegins.map(\.1)
    #expect(replies.allBegins.map(\.0) == [7, 7])
    #expect(tokens.count == 2 && tokens.allSatisfy { $0 != 0 } && Set(tokens).count == 2, "both requests are taken")
    guard tokens.count == 2 else { return }
    a.recognise(tokens[0], image: Data("a".utf8)) { replies.reply($0) }
    b.recognise(tokens[1], image: Data("b".utf8)) { replies.reply($0) }
    guard await wait(until: { inside.value >= 2 }) else { return }
    #expect(inside.value == 2, "both recognise at the same time")
    gate.open()
    guard await wait(until: { replies.allReplies.count >= 2 }) else { return }
    #expect(kinds(replies.allReplies) == ["lines", "lines"])

    a.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.count == 3 && replies.allBegins[2].1 != 0, "the process takes a request after answering")
    #expect(exits.all.isEmpty)
}

@Test(.timeLimit(.minutes(2)))
func issue1107HostRefusesAnUnknownForeignOrUsedToken() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits)
    let a = host.makeSession(), b = host.makeSession()
    a.begin { replies.begin($0, $1) }
    guard let token = replies.allBegins.first?.1, token != 0 else { Issue.record("expected a token"); return }
    b.recognise(token, image: Data("x".utf8)) { replies.reply($0) }
    a.recognise(token &+ 1000, image: Data("x".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 2 }) else { return }
    #expect(kinds(replies.allReplies) == ["rejected", "rejected"], "another connection's or an unknown token")
    a.recognise(token, image: Data("x".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 3 }) else { return }
    a.recognise(token, image: Data("x".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 4 }) else { return }
    #expect(kinds(replies.allReplies) == ["rejected", "rejected", "lines", "rejected"], "a token is used once")
}

@Test(.timeLimit(.minutes(2)))
func issue1107HostWhoseRecogniserFailedTakesNoMoreAndEndsWhenIdle() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies(), gate = Latch()
    defer { gate.open() }
    let host = makeHost(scheduled, exits) { image throws(TextRecognitionError) in
        if image == Data("fail".utf8) { throw purged }
        await gate.wait()
        return lines
    }
    let slow = host.makeSession(), failing = host.makeSession(), later = host.makeSession()
    slow.begin { replies.begin($0, $1) }
    failing.begin { replies.begin($0, $1) }
    let tokens = replies.allBegins.map(\.1)
    guard tokens.count == 2 else { Issue.record("expected two tokens"); return }
    slow.recognise(tokens[0], image: Data("slow".utf8)) { replies.reply($0) }
    failing.recognise(tokens[1], image: Data("fail".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 1 }) else { return }
    #expect(kinds(replies.allReplies) == ["failed \(purged)"])

    later.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.count == 3 && replies.allBegins[2].1 == 0, "a process whose recogniser failed takes no more")
    scheduled.fireAll(after: .seconds(1))
    #expect(exits.all.isEmpty, "the request still running is not cut off")

    gate.open()
    guard await wait(until: { replies.allReplies.count >= 2 }) else { return }
    #expect(kinds(replies.allReplies) == ["failed \(purged)", "lines"])
    #expect(scheduled.delays.contains(.seconds(1)), "it ends a second after its last request")
    scheduled.fireAll(after: .seconds(1))
    scheduled.fireAll(after: .seconds(1))
    #expect(exits.all == ["exit"], "once")
}

@Test(.timeLimit(.minutes(2)))
func issue1107FailureClosesAdmissionBeforeItsReplyAndRejectsTakenTokens() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies(), started = Counter()
    let host = makeHost(scheduled, exits) { image throws(TextRecognitionError) in
        started.add()
        if image == Data("fail".utf8) { throw purged }
        return lines
    }
    let failing = host.makeSession(), taken = host.makeSession(), reentrant = host.makeSession()
    failing.begin { replies.begin($0, $1) }
    taken.begin { replies.begin($0, $1) }
    let tokens = replies.allBegins.map(\.1)
    guard tokens.count == 2 else { Issue.record("expected two tokens"); return }
    failing.recognise(tokens[0], image: Data("fail".utf8)) { data in
        reentrant.begin { replies.begin($0, $1) }
        taken.recognise(tokens[1], image: Data("late".utf8)) { replies.reply($0) }
        replies.reply(data)
    }
    guard await wait(until: { replies.allReplies.count >= 2 }) else { return }
    #expect(replies.allBegins.last?.1 == 0)
    #expect(kinds(replies.allReplies).contains("rejected"))
    #expect(started.value == 1, "a taken but unstarted request never reaches the recogniser")
}

@Test(.timeLimit(.minutes(2)), arguments: [TextRecognitionError.invalidImage, .cancelled])
func issue1107HostKeepsServingAfterAnInvalidImageOrCancel(expected: TextRecognitionError) async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits) { _ throws(TextRecognitionError) in throw expected }
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    guard let token = replies.allBegins.first?.1 else { Issue.record("expected a token"); return }
    session.recognise(token, image: Data("x".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 1 }) else { return }
    #expect(kinds(replies.allReplies) == ["failed \(expected)"])
    session.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.count == 2 && replies.allBegins[1].1 != 0, "the recogniser itself did not fail")
    #expect(!scheduled.delays.contains(.seconds(1)))
    #expect(exits.all.isEmpty)
}

@Test(.timeLimit(.minutes(2)))
func issue1107HostEndsAfterAMinuteWithoutARequestAndRefusesWhileEnding() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits)
    #expect(scheduled.delays == [.seconds(60)], "it ends by itself after a minute without a request")
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    scheduled.fire(0)
    #expect(exits.all.isEmpty, "a taken request keeps it running")
    guard let token = replies.allBegins.first?.1 else { Issue.record("expected a token"); return }
    session.recognise(token, image: Data("x".utf8)) { replies.reply($0) }
    guard await wait(until: { replies.allReplies.count >= 1 }) else { return }
    guard await wait(until: { scheduled.delays.count >= 2 }) else { return }
    #expect(scheduled.delays == [.seconds(60), .seconds(60)], "the minute starts again after the last request")
    scheduled.fire(0)
    #expect(exits.all.isEmpty, "an earlier minute no longer counts")
    scheduled.fire(1)
    #expect(exits.all == ["exit"])
    session.begin { replies.begin($0, $1) }
    #expect(replies.allBegins.count == 2 && replies.allBegins[1].1 == 0, "a request while it ends goes elsewhere")
    scheduled.fire(1)
    #expect(exits.all == ["exit"])
}

@Test(.timeLimit(.minutes(2)))
func issue1107HostConnectionEndReleasesItsUnsentRequest() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits)
    let session = host.makeSession()
    session.begin { replies.begin($0, $1) }
    scheduled.fire(0)
    #expect(exits.all.isEmpty)
    session.connectionEnded()
    #expect(scheduled.delays == [.seconds(60), .seconds(60)])
    scheduled.fire(1)
    #expect(exits.all == ["exit"], "a request whose connection ended does not keep the process alive")
}

@Test(.timeLimit(.minutes(2)))
func issue1107LateBeginCancelCanAddAnIdleRound() async {
    let scheduled = Scheduled(), exits = Log(), replies = Replies()
    let host = makeHost(scheduled, exits)
    let late = host.makeSession(), next = host.makeSession()
    // Hold the first begin answer in `replies` until the exchange has already given up.
    late.begin { replies.begin($0, $1) }
    let exchange = FreshProcessExchange()
    exchange.handle(.beginTimedOut)
    guard let token = replies.allBegins.first?.1 else { Issue.record("expected late token"); return }
    let claimed = exchange.claim(7, cancel: {})
    #expect(!claimed, "a late begin is not accepted by the timed-out client")
    late.cancel(token)
    next.begin { replies.begin($0, $1) }
    guard let second = replies.allBegins.last?.1 else { Issue.record("expected next token"); return }
    next.recognise(second, image: Data("next".utf8)) { replies.reply($0) }
    guard await wait(until: { !replies.allReplies.isEmpty }) else { return }
    #expect(kinds(replies.allReplies) == ["lines"])
    #expect(scheduled.delays.filter { $0 == .seconds(60) }.count == 3,
            "launch, abandoned token, and answered request each start an idle round")
}

// MARK: Exchange

private enum Seen: Equatable {
    case waiting, refused, lost, answered(Int32), failed(Int32?, FreshProcessFailure)
}

private func seen(_ events: [FreshProcessExchange.Event]) -> Seen {
    let exchange = FreshProcessExchange()
    for event in events { exchange.handle(event) }
    switch exchange.outcome {
    case nil: return .waiting
    case .refused?: return .refused
    case .lost?: return .lost
    case .answered(let answer)?: return same(answer.lines, lines) ? .answered(answer.processID) : .answered(-1)
    case .failed(let processID, let failure)?: return .failed(processID, failure)
    }
}

@Test func issue1107ExchangeMapsEveryEnding() {
    let reply = TextRecognitionServiceReply.lines(lines).encoded()
    func failed(_ reason: TextRecognitionError) -> Data { TextRecognitionServiceReply.failed(reason).encoded() }
    let cases: [([FreshProcessExchange.Event], Seen)] = [
        ([.accepted(9), .reply(reply)], .answered(9)),
        ([.refused], .refused),
        ([.ended], .lost),
        ([.beginTimedOut], .lost),
        ([.accepted(1), .beginTimedOut], .waiting),
        ([.cancelled], .failed(nil, .init(stage: .connect, reason: .cancelled))),
        ([.accepted(1), .cancelled], .failed(1, .init(stage: .recognise, reason: .cancelled))),
        ([.accepted(1), .ended], .failed(1, .init(stage: .recognise, reason: .interrupted))),
        ([.accepted(1), .reply(Data("x".utf8))], .failed(1, .init(stage: .reply, reason: .undecodable))),
        ([.accepted(1), .reply(TextRecognitionServiceReply.rejected.encoded())], .refused),
        ([.accepted(1), .reply(failed(.invalidImage))], .failed(1, .init(stage: .recognise, reason: .invalidImage))),
        ([.accepted(1), .reply(failed(.cancelled))], .failed(1, .init(stage: .recognise, reason: .cancelled))),
        ([.accepted(1), .reply(failed(.recognitionFailed(domain: "d", code: 2)))],
         .failed(1, .init(stage: .recognise, reason: .recognitionFailed(domain: "d", code: 2)))),
    ]
    for (events, expected) in cases {
        #expect(seen(events) == expected, "\(events)")
    }
}

@Test func issue1107ExchangeKeepsTheFirstOutcome() {
    let reply = TextRecognitionServiceReply.lines(lines).encoded()
    #expect(seen([.accepted(1), .reply(reply), .ended, .cancelled]) == .answered(1))
    #expect(seen([.accepted(1), .ended, .reply(reply)]) == .failed(1, .init(stage: .recognise, reason: .interrupted)))
    #expect(seen([.cancelled, .accepted(1), .reply(reply)]) == .failed(nil, .init(stage: .connect, reason: .cancelled)))
    #expect(seen([.ended, .accepted(1), .reply(reply)]) == .lost)
    #expect(seen([.refused, .ended]) == .refused)
}

@Test func issue1107TakenTokenAfterCancellationIsReleasedWithoutAnImage() {
    let exchange = FreshProcessExchange(), cancelled = Counter()
    exchange.handle(.cancelled)
    let claimed = exchange.claim(77, cancel: { cancelled.add() })
    #expect(!claimed, "late begin cannot claim a cancelled request")
    #expect(cancelled.value == 0, "caller releases the rejected late token")
    guard case .failed(nil, let failure)? = exchange.outcome else { Issue.record("expected cancellation"); return }
    #expect(failure == FreshProcessFailure(stage: .connect, reason: .cancelled))
}

@Test func issue1107CancellationBetweenClaimAndImageSendReleasesTheToken() {
    let exchange = FreshProcessExchange(), service = DelayedBeginService()
    let claimed = exchange.claim(100, cancel: { service.cancel(7) })
    #expect(claimed)
    exchange.handle(.cancelled)
    exchange.sendImageUnlessCancelled(token: 7, image: Data("must not send".utf8), service: service) { _ in }
    #expect(service.imageCount == 0)
    #expect(service.cancelCount == 2, "the cancellation and late send each release the token")

    let live = FreshProcessExchange(), liveService = DelayedBeginService(), replies = Replies()
    let liveClaimed = live.claim(101, cancel: { liveService.cancel(8) })
    #expect(liveClaimed)
    live.sendImageUnlessCancelled(token: 8, image: Data("send".utf8), service: liveService) { replies.reply($0) }
    #expect(liveService.imageCount == 1)
    #expect(liveService.cancelCount == 0)
    #expect(kinds(replies.allReplies) == ["lines"])
}

@Test(.timeLimit(.minutes(2)))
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
    guard case .answered(let answer) = result else { Issue.record("expected the answer"); return }
    #expect(answer.processID == 5)

    let early = FreshProcessExchange(), notStarted = Log()
    early.handle(.cancelled)
    let settled = await early.awaitOutcome(start: { notStarted.add("start") })
    guard case .failed(nil, let failure) = settled else { Issue.record("expected the cancellation"); return }
    #expect(failure == FreshProcessFailure(stage: .connect, reason: .cancelled))
    #expect(notStarted.all.isEmpty, "a settled request sends nothing")
}

// MARK: Client

@Test(.timeLimit(.minutes(2)))
func issue1107MissingServiceFailsAtConnectQuickly() async {
    let client = XPCFreshProcessTextRecognition(serviceName: "io.github.anzchy.mado.no-such-service-1107")
    do throws(FreshProcessFailure) {
        _ = try await client.request(Data("image".utf8))
        Issue.record("a missing service must not answer")
    } catch {
        #expect(error == FreshProcessFailure(stage: .connect, reason: .unavailable))
    }
    #expect(XPCFreshProcessTextRecognition().serviceName == "io.github.anzchy.mado.text-recognition")
}

// MARK: Client against a stand-in for launchd

/// An in-process XPC listener in the place of launchd: the first connection with no live host starts one under the
/// next process ID; the host's exit ends every connection to it, as a process exit would.
private final class ServiceRig: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    typealias Recognise = @Sendable (Int32, Data) async throws(TextRecognitionError) -> [TextRecognitionLine]

    private let listener = NSXPCListener.anonymous()
    private let lock = NSLock()
    private let idle: Duration
    private let schedule: TextRecognitionServiceHost.Schedule
    private let recognise: Recognise
    private var host: TextRecognitionServiceHost?
    private var processID: Int32 = 99
    private var connections: [NSXPCConnection] = []
    private var started: [Int32] = []

    init(idle: Duration = .seconds(60), schedule: @escaping TextRecognitionServiceHost.Schedule = TextRecognitionServiceHost.later,
         recognise: @escaping Recognise) {
        self.idle = idle
        self.schedule = schedule
        self.recognise = recognise
        super.init()
        listener.delegate = self
        listener.resume()
    }

    var launches: [Int32] { lock.lock(); defer { lock.unlock() }; return started }
    var running: Int32? { lock.lock(); defer { lock.unlock() }; return host == nil ? nil : processID }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        lock.lock()
        if host == nil {
            processID += 1
            let id = processID, recognise = recognise, schedule = schedule
            started.append(id)
            host = TextRecognitionServiceHost(processID: id, recognise: { image throws(TextRecognitionError) in
                try await recognise(id, image)
            }, idleLimit: idle, exitGrace: .seconds(1), schedule: schedule, exit: { [weak self] in self?.end(id) })
        }
        let current = host!
        connections.append(connection)
        lock.unlock()
        return current.listener(listener, shouldAcceptNewConnection: connection)
    }

    func end(_ id: Int32) {
        lock.lock()
        guard host != nil, processID == id else { lock.unlock(); return }
        host = nil
        let ended = connections
        connections = []
        lock.unlock()
        for connection in ended { connection.invalidate() }
    }

    func crash() { if let id = running { end(id) } }

    func client(_ attempts: Attempts, beginWait: Duration = .seconds(90)) -> XPCFreshProcessTextRecognition {
        let endpoint = listener.endpoint
        return XPCFreshProcessTextRecognition(connections: ServiceConnections { NSXPCConnection(listenerEndpoint: endpoint) },
                                              beginWait: beginWait, endWait: .seconds(90),
                                              onAttempt: { attempts.add($0) })
    }

    func stop() { crash(); listener.invalidate() }
}

private final class Attempts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [FreshProcessAttempt] = []
    func add(_ value: FreshProcessAttempt) { lock.lock(); values.append(value); lock.unlock() }
    var all: [FreshProcessAttempt] { lock.lock(); defer { lock.unlock() }; return values }
}

private final class DelayedBeginService: NSObject, TextRecognitionServiceXPC, @unchecked Sendable {
    private let lock = NSLock()
    private var firstBegin = true
    private var beginReply: (@Sendable (Int32, UInt64) -> Void)?
    private var images = 0
    private var cancelled = 0

    func begin(reply: @escaping @Sendable (Int32, UInt64) -> Void) {
        lock.lock()
        if firstBegin {
            firstBegin = false
            beginReply = reply
            lock.unlock()
        } else {
            lock.unlock()
            reply(200, 2)
        }
    }
    func recognise(_ token: UInt64, image: Data, reply: @escaping @Sendable (Data) -> Void) {
        lock.lock(); images += 1; lock.unlock()
        reply(TextRecognitionServiceReply.lines(lines).encoded())
    }
    func cancel(_ token: UInt64) { lock.lock(); cancelled += 1; lock.unlock() }
    var hasBegin: Bool { lock.lock(); defer { lock.unlock() }; return beginReply != nil }
    var imageCount: Int { lock.lock(); defer { lock.unlock() }; return images }
    var cancelCount: Int { lock.lock(); defer { lock.unlock() }; return cancelled }
    func releaseBegin() {
        lock.lock(); let reply = beginReply; beginReply = nil; lock.unlock()
        reply?(200, 1)
    }
}

private final class DelayedBeginRig: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let service = DelayedBeginService()
    private let listener = NSXPCListener.anonymous()
    private let lock = NSLock()
    private var clientConnection: NSXPCConnection?
    init(start: Bool = true) {
        super.init()
        listener.delegate = self
        if start { listener.resume() }
    }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = TextRecognitionServiceInterface.make()
        connection.exportedObject = service
        connection.resume()
        return true
    }
    func client() -> XPCFreshProcessTextRecognition {
        let endpoint = listener.endpoint
        return XPCFreshProcessTextRecognition(connections: ServiceConnections { [self] in
            let connection = NSXPCConnection(listenerEndpoint: endpoint)
            lock.lock(); clientConnection = connection; lock.unlock()
            return connection
        },
                                              beginWait: .seconds(3600), endWait: .seconds(90), onAttempt: { _ in })
    }
    func probeOnClientConnection() async -> (Int32, UInt64)? {
        let connection = lock.withLock { clientConnection }
        guard let connection else { return nil }
        return await withCheckedContinuation { continuation in
            guard let service = connection.remoteObjectProxyWithErrorHandler({ _ in
                continuation.resume(returning: nil)
            }) as? TextRecognitionServiceXPC else { continuation.resume(returning: nil); return }
            service.begin { continuation.resume(returning: ($0, $1)) }
        }
    }
    func line() -> ServiceLine { ServiceLine(NSXPCConnection(listenerEndpoint: listener.endpoint)) }
    func stop() { listener.invalidate() }
}

@Test(.timeLimit(.minutes(2)))
func issue1107CancelledEndWaiterReturnsAndIsRemoved() async {
    let rig = DelayedBeginRig()
    defer { rig.stop() }
    let line = rig.line(), returned = Counter()
    let waiter = Task {
        await line.waitForEnd(timeout: .seconds(3600))
        returned.add()
    }
    guard await wait(until: { line.endWaiterCount == 1 }) else { waiter.cancel(); return }
    waiter.cancel()
    await waiter.value
    #expect(returned.value == 1)
    #expect(line.endWaiterCount == 0)

    // The timer path also removes its waiter without an ended process.
    let timer = Task { await line.waitForEnd(timeout: .zero) }
    await timer.value
    #expect(line.endWaiterCount == 0)
}

private final class RigBox: @unchecked Sendable { var rig: ServiceRig? }

private let failedThere = FreshProcessFailure(stage: .recognise,
                                              reason: .recognitionFailed(domain: "com.apple.TextRecognition", code: 13))

@Test(.timeLimit(.minutes(2)))
func issue1107FreshProcessProtocolReturnsOnlyTheRecognisedLines() async throws {
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in lines }
    defer { rig.stop() }
    let attempts = Attempts()
    let answer = try await rig.client(attempts).recogniseLines(Data("image".utf8))
    #expect(same(answer, lines))
    #expect(attempts.all == [FreshProcessAttempt(processID: 100, failure: nil)])
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientReusesTheLiveProcessInARowAndAtOnce() async throws {
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in lines }
    defer { rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    let first = try await client.request(Data("a".utf8))
    let second = try await client.request(Data("b".utf8))
    async let c = client.request(Data("c".utf8))
    async let d = client.request(Data("d".utf8))
    let (third, fourth) = try await (c, d)
    let answers = [first, second, third, fourth]
    #expect(answers.map(\.processID) == [100, 100, 100, 100], "one live process serves them all")
    #expect(answers.allSatisfy { same($0.lines, lines) })
    #expect(rig.launches == [100], "no relaunch, so no launch wait")
    #expect(attempts.all == Array(repeating: FreshProcessAttempt(processID: 100, failure: nil), count: 4))
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientRetriesOnceInANewProcessAfterAFailureThere() async throws {
    let rig = ServiceRig { processID, _ throws(TextRecognitionError) in
        if processID == 100 { throw purged }
        return lines
    }
    defer { rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    let answer = try await client.request(Data("a".utf8))
    #expect(answer.processID == 101, "the attempt after the failure runs in another process")
    #expect(same(answer.lines, lines))
    #expect(attempts.all == [FreshProcessAttempt(processID: 100, failure: failedThere),
                             FreshProcessAttempt(processID: 101, failure: nil)])
    #expect(rig.launches == [100, 101])
    let next = try await client.request(Data("b".utf8))
    #expect(next.processID == 101, "the new process stays and serves the next request")
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientReportsTheSecondFailureAfterTwoProcesses() async {
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in throw purged }
    defer { rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    do throws(FreshProcessFailure) {
        _ = try await client.request(Data("a".utf8))
        Issue.record("both attempts fail")
    } catch {
        #expect(error == failedThere)
    }
    #expect(attempts.all == [FreshProcessAttempt(processID: 100, failure: failedThere),
                             FreshProcessAttempt(processID: 101, failure: failedThere)], "one more attempt, then the error")
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientNeverRetriesAnInvalidImage() async {
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in throw .invalidImage }
    defer { rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    do throws(FreshProcessFailure) {
        _ = try await client.request(Data("a".utf8))
        Issue.record("an invalid image has no text")
    } catch {
        #expect(error == FreshProcessFailure(stage: .recognise, reason: .invalidImage))
    }
    #expect(attempts.all.map(\.processID) == [100])
    #expect(rig.running == 100, "the process stays")
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientReportsACrashWithoutAnotherAttempt() async {
    let box = RigBox(), release = Latch()
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in
        box.rig?.crash()
        await release.wait()
        return lines
    }
    box.rig = rig
    defer { release.open(); rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    do throws(FreshProcessFailure) {
        _ = try await client.request(Data("a".utf8))
        Issue.record("the process ended without an answer")
    } catch {
        #expect(error == FreshProcessFailure(stage: .recognise, reason: .interrupted))
    }
    #expect(attempts.all.map(\.processID) == [100])
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientRequestAfterTheIdleEndGetsANewProcess() async throws {
    // The idle end is an event the test fires, not a time: under load a real short idle limit could end the process
    // before its first request arrived, and the client would rightly go to another one.
    let scheduled = Scheduled(), idle = Duration.seconds(60)
    let rig = ServiceRig(idle: idle, schedule: { scheduled.add($0, $1) }) { _, _ throws(TextRecognitionError) in lines }
    defer { rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts, beginWait: .seconds(3600))
    let first = try await client.request(Data("a".utf8))
    guard await wait(until: { scheduled.delays.filter { $0 == idle }.count >= 2 }) else { return }
    #expect(first.processID == 100)
    scheduled.fireAll(after: idle)
    guard await wait(until: { rig.running == nil }) else { return }
    #expect(rig.running == nil, "it ended by itself")
    let after = try await client.request(Data("b".utf8))
    #expect(after.processID != first.processID, "a new process, not an error")
    #expect(rig.launches.contains(after.processID))
    #expect(attempts.all.allSatisfy { $0.failure == nil })
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientCancellingOneRequestLeavesTheOther() async throws {
    let gate = Latch(), entered = Counter()
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in
        entered.add()
        await gate.wait()
        return lines
    }
    defer { gate.open(); rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    let cancelled = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("a".utf8)) }
    let kept = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("b".utf8)) }
    guard await wait(until: { entered.value >= 2 }) else { return }
    #expect(entered.value == 2)
    cancelled.cancel()
    // The service holds both requests until `gate` opens below, so this result cannot have waited for it.
    let result = await cancelled.result
    if case .failure(let failure) = result {
        #expect(failure as? FreshProcessFailure == FreshProcessFailure(stage: .recognise, reason: .cancelled))
    } else {
        Issue.record("a cancelled request gives no text")
    }
    gate.open()
    let answer = try await kept.value
    #expect(answer.processID == 100 && same(answer.lines, lines), "the other request is not disturbed")
    #expect(rig.launches == [100])
    #expect(rig.running == 100, "cancelling did not end the process")
}

@Test(.timeLimit(.minutes(2)))
func issue1107CancellationBeforeBeginReplyNeverSendsTheImage() async {
    let rig = DelayedBeginRig()
    defer { rig.stop() }
    let client = rig.client()
    let request = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in
        try await client.request(Data("must not send".utf8))
    }
    guard await wait(until: { rig.service.hasBegin }) else { return }
    request.cancel()
    _ = await request.result
    rig.service.releaseBegin()
    guard await wait(until: { rig.service.cancelCount >= 1 }) else { return }
    let laterBegin = await rig.probeOnClientConnection()
    #expect(laterBegin?.0 == 200 && laterBegin?.1 == 2,
            "a later message on the same connection was answered after cancellation")
    #expect(rig.service.imageCount == 0)
    #expect(rig.service.cancelCount == 1, "the token is released after its late begin answer")
}

@Test(.timeLimit(.minutes(2)))
func issue1107CancelledVisionPassDoesNotBlockTheNextOneBeyondThatPass() async throws {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let image = try Data(contentsOf: root.appendingPathComponent("TestAssets/TextRecognition/mixed.png"))
    let entered = AsyncStream<Void>.makeStream()
    let provider = OnDeviceTextRecognitionProvider(performRequest: { handler, request in
        entered.continuation.yield(())
        try handler.perform([request])
    })
    let first = Task { try await provider.recogniseLines(image, priority: .userInitiated) }
    for await _ in entered.stream { break }
    first.cancel()
    let clock = ContinuousClock(), start = clock.now
    let next = try await provider.recogniseLines(image, priority: .userInitiated)
    let milliseconds = (clock.now - start).components
    print("issue1107 cancelled Vision pass to next answer: \(milliseconds.seconds * 1_000 + milliseconds.attoseconds / 1_000_000_000_000_000) ms")
    #expect(!next.isEmpty)
    let warmStart = clock.now
    _ = try await provider.recogniseLines(image, priority: .userInitiated)
    let warm = (clock.now - warmStart).components
    print("issue1107 subsequent uncancelled Vision pass: \(warm.seconds * 1_000 + warm.attoseconds / 1_000_000_000_000_000) ms")
    _ = await first.result
}

@Test(.timeLimit(.minutes(2)))
func issue1107CancelledRequestReachesOnlyItsServiceTask() async throws {
    let entered = Counter(), cancelled = Counter(), gate = Latch()
    let rig = ServiceRig { _, _ throws(TextRecognitionError) in
        entered.add()
        let value = await withTaskCancellationHandler {
            await gate.wait()
            return lines
        } onCancel: { cancelled.add() }
        if Task.isCancelled { throw TextRecognitionError.cancelled }
        return value
    }
    defer { gate.open(); rig.stop() }
    let client = rig.client(Attempts())
    let first = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("first".utf8)) }
    let second = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("second".utf8)) }
    guard await wait(until: { entered.value >= 2 }) else { return }
    first.cancel()
    _ = await first.result
    guard await wait(until: { cancelled.value >= 1 }) else { return }
    gate.open()
    #expect(try await second.value.processID == 100)
    try? await Task.sleep(for: .milliseconds(200))
    #expect(cancelled.value == 1, "only the first service task is cancelled")
}

@Test(.timeLimit(.minutes(2)))
func issue1107ClientNeverSendsToAFailedProcessThatIsStillFinishingAnother() async throws {
    let gate = Latch(), entered = Counter()
    let rig = ServiceRig { processID, image throws(TextRecognitionError) in
        if image == Data("fail".utf8), processID == 100 { throw purged }
        if image == Data("slow".utf8) { entered.add(); await gate.wait() }
        return lines
    }
    defer { gate.open(); rig.stop() }
    let attempts = Attempts(), client = rig.client(attempts)
    let slow = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("slow".utf8)) }
    guard await wait(until: { entered.value >= 1 }) else { return }
    let failing = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("fail".utf8)) }
    guard await wait(until: { attempts.all.contains(FreshProcessAttempt(processID: 100, failure: failedThere)) }) else { return }
    let late = Task { () throws(FreshProcessFailure) -> FreshProcessAnswer in try await client.request(Data("late".utf8)) }
    try? await Task.sleep(for: .milliseconds(300))
    #expect(rig.launches == [100], "no second process while the failed one still finishes a request")
    #expect(attempts.all.map(\.processID) == [100], "nothing more was sent to the failed process")

    gate.open()
    #expect(try await slow.value.processID == 100, "the running request is not cut off")
    #expect(try await failing.value.processID == 101)
    #expect(try await late.value.processID == 101, "a request that arrives meanwhile also goes to the new process")
    #expect(rig.launches == [100, 101])
}
