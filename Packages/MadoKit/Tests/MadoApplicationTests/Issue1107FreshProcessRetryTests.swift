import Foundation
import Testing
@testable import MadoApplication

// #1107: when On-device Recognition fails in the running process, the same image is recognised once in a fresh
// process. These tests inject the in-process failure and the fresh-process port; nothing here needs macOS 27, a purged
// cache or the network.

private let purged = TextRecognitionError.recognitionFailed(domain: "com.apple.TextRecognition", code: 13)
private let image = Data("image-bytes".utf8)

private func line(_ text: String, _ y: Double) -> TextRecognitionLine {
    TextRecognitionLine(text: text, box: CGRect(x: 0.1, y: y, width: 0.3, height: 0.05),
                        characterBoxes: text.indices.enumerated().map { index, _ in
                            CGRect(x: 0.1 + 0.01 * Double(index), y: y, width: 0.01, height: 0.05)
                        })
}
private let freshLines = [line("第一行 first", 0.8), line("second", 0.4)]

private func same(_ a: [TextRecognitionLine], _ b: [TextRecognitionLine]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { $0.text == $1.text && $0.box == $1.box && $0.characterBoxes == $1.characterBoxes }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
}

private func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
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

private struct InProcess: OnDeviceTextRecognitionProviding {
    var error: TextRecognitionError?
    var text = "in process"
    var calls = Calls()
    func recognise(_ data: Data) async throws(TextRecognitionError) -> String {
        calls.add("recognise")
        if let error { throw error }
        return text
    }
    func recogniseLines(_ data: Data) async throws(TextRecognitionError) -> [TextRecognitionLine] {
        calls.add("recogniseLines")
        if let error { throw error }
        return text.isEmpty ? [] : [line(text, 0.5)]
    }
}

/// The fresh-process port: answers from `result`, or waits until cancelled (or forever when `ignoresCancel`).
private struct Fresh: FreshProcessTextRecognising {
    enum Mode { case lines([TextRecognitionLine]), failure(FreshProcessFailure), wait, waitIgnoringCancel, echo }
    var mode: Mode
    var calls = Calls()
    var images = Calls()
    var cancelled = Calls()
    func recogniseLines(_ data: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        calls.add("fresh"); images.add(String(decoding: data, as: UTF8.self))
        switch mode {
        case .lines(let lines): return lines
        case .failure(let failure): throw failure
        case .echo:
            try? await Task.sleep(for: .milliseconds(20))
            return [line(String(decoding: data, as: UTF8.self), 0.5)]
        case .wait:
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            cancelled.add("cancelled")
            throw FreshProcessFailure(stage: .recognise, reason: .cancelled)
        case .waitIgnoringCancel:
            try? await Task.sleep(for: .seconds(60))
            throw FreshProcessFailure(stage: .recognise, reason: .interrupted)
        }
    }
}

private struct CancellationObservedFresh: FreshProcessTextRecognising {
    let started: Calls
    let cancelled: Calls

    func recogniseLines(_ data: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
        started.add("started")
        await withTaskCancellationHandler {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(5)) }
                catch { break }
            }
        } onCancel: {
            cancelled.add("cancelled")
        }
        throw FreshProcessFailure(stage: .recognise, reason: .cancelled)
    }
}

private func retrying(_ inProcess: InProcess, _ fresh: any FreshProcessTextRecognising, log: Calls = Calls(),
                      sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) })
    -> FreshProcessRetryingTextRecognition {
    FreshProcessRetryingTextRecognition(inProcess: inProcess, freshProcess: fresh, timeout: .seconds(30), sleep: sleep,
                                        log: { log.add($0) })
}

@Test(.timeLimit(.minutes(2))) func issue1107OutcomeArrivingBeforeAttachmentIsDeliveredOnce() async {
    let once = OnceOutcome(), ended = Calls()
    once.resume(.lines(freshLines))
    let outcome = await withCheckedContinuation { continuation in once.attach(continuation) }
    guard case .lines(let actual) = outcome else { Issue.record("expected early lines"); return }
    #expect(same(actual, freshLines))
    once.onEnd { ended.add("end") }
    once.resume(.failed(.init(stage: .reply, reason: .undecodable)))
    #expect(ended.all == ["end"])
    #expect(Mirror(reflecting: once).descendant("outcome") as? RetryOutcome == nil,
            "delivered lines must not remain in OnceOutcome")
}

@Test(.timeLimit(.minutes(2)))
func issue1107EarlyAnswerCancelsTheInjectedTimer() async throws {
    let timerStarted = Calls(), timerCancelled = Calls()
    struct AnswerAfterTimer: FreshProcessTextRecognising {
        let started: Calls
        func recogniseLines(_ data: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
            while started.all.isEmpty {
                do { try await Task.sleep(for: .milliseconds(5)) }
                catch { throw .init(stage: .recognise, reason: .cancelled) }
            }
            return freshLines
        }
    }
    let retry = retrying(InProcess(error: purged), AnswerAfterTimer(started: timerStarted), sleep: { _ in
        try await withTaskCancellationHandler {
            timerStarted.add("started")
            try await Task.sleep(for: .seconds(60))
        } onCancel: {
            timerCancelled.add("cancelled")
        }
    })
    let lines = try await retry.recogniseLines(image)
    #expect(same(lines, freshLines))
    #expect(timerStarted.all == ["started"])
    #expect(timerCancelled.all == ["cancelled"], "the timer ends before an early answer is returned")
}

@Test(.timeLimit(.minutes(2)))
func issue1107LimitCancelsWorkerBeforeReturning() async {
    let started = Calls(), cancelled = Calls()
    let fresh = CancellationObservedFresh(started: started, cancelled: cancelled)
    let retry = FreshProcessRetryingTextRecognition(inProcess: InProcess(error: purged), freshProcess: fresh,
                                                    sleep: { _ in
                                                        while started.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
                                                    }, log: { _ in })
    do throws(TextRecognitionError) {
        _ = try await retry.recogniseLines(image)
        Issue.record("the limit must win")
    } catch { #expect(error == purged) }
    #expect(cancelled.all == ["cancelled"], "worker cancellation must precede the returned outcome")
}

@Test(.timeLimit(.minutes(2)))
func issue1107CallerCancelCancelsWorkerBeforeReturning() async {
    let started = Calls(), cancelled = Calls()
    let fresh = CancellationObservedFresh(started: started, cancelled: cancelled)
    let retry = retrying(InProcess(error: purged), fresh)
    let run = Task { () throws(TextRecognitionError) -> [TextRecognitionLine] in try await retry.recogniseLines(image) }
    guard await waitFor({ !started.all.isEmpty }) else { return }
    run.cancel()
    let result = await run.result
    switch result {
    case .success: Issue.record("a cancelled request returned lines")
    case .failure(let error): #expect(error as? TextRecognitionError == .cancelled)
    }
    #expect(cancelled.all == ["cancelled"], "worker cancellation must precede the returned outcome")
}

@Test(.timeLimit(.minutes(2)))
func issue1107NamedDefaultSleepSurvivesTwoThousandEarlyAnswers() async throws {
    let retry = FreshProcessRetryingTextRecognition(inProcess: InProcess(error: purged),
                                                    freshProcess: Fresh(mode: .lines(freshLines)),
                                                    log: { _ in })
    for _ in 0..<2_000 {
        let lines = try await retry.recogniseLines(image)
        #expect(same(lines, freshLines))
    }
}

@Test(.timeLimit(.minutes(2)))
func issue1107RetryWorkerInheritsCallerPriority() async throws {
    final class Priority: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TaskPriority?
        func set(_ priority: TaskPriority) { lock.lock(); value = priority; lock.unlock() }
        var observed: TaskPriority? { lock.lock(); defer { lock.unlock() }; return value }
    }
    struct Port: FreshProcessTextRecognising {
        let priority: Priority
        func recogniseLines(_ data: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine] {
            priority.set(Task.currentPriority)
            return freshLines
        }
    }
    let priority = Priority()
    let retry = retrying(InProcess(error: purged), Port(priority: priority))
    let run = Task(priority: .high) { try await retry.recogniseLines(image) }
    _ = try await run.value
    #expect(priority.observed == .high)
}

@Test(.timeLimit(.minutes(2)))
func issue1107DefaultRetryTimeoutUsesTheFreshAnswer() async throws {
    let events = Calls()
    let retry = FreshProcessRetryingTextRecognition(inProcess: InProcess(error: purged),
                                                    freshProcess: Fresh(mode: .lines(freshLines)),
                                                    log: { events.add($0) })
    let result = try await retry.recogniseLines(image)
    #expect(same(result, freshLines))
    #expect(events.all == ["onDevice inProcess=failed domain=com.apple.TextRecognition code=13",
                           "onDevice retry=ok"])
}

@Test(.timeLimit(.minutes(2)))
func issue1107DefaultSleepTimesOutAndCancelsTheFreshWorker() async {
    let fresh = Fresh(mode: .wait), events = Calls()
    let retry = FreshProcessRetryingTextRecognition(inProcess: InProcess(error: purged),
                                                    freshProcess: fresh, timeout: .milliseconds(50),
                                                    log: { events.add($0) })
    do throws(TextRecognitionError) {
        _ = try await retry.recogniseLines(image)
        Issue.record("the fresh process must time out")
    } catch {
        #expect(error == purged)
    }
    guard await waitFor({ !fresh.cancelled.all.isEmpty }) else { return }
    #expect(fresh.cancelled.all == ["cancelled"])
    #expect(events.all.contains("onDevice retry=failed stage=timeout reason=timedOut"))
}

// MARK: AC-1

@Test(.timeLimit(.minutes(2)))
func issue1107InProcessFailureRetriesOnceInAFreshProcess() async throws {
    let inProcess = InProcess(error: purged), fresh = Fresh(mode: .lines(freshLines))
    let text = try await retrying(inProcess, fresh).recognise(image)
    #expect(text == "第一行 first\nsecond")
    #expect(inProcess.calls.all == ["recognise"], "the in-process path runs first, once")
    #expect(fresh.calls.all == ["fresh"], "exactly one retry")
    #expect(fresh.images.all == ["image-bytes"], "the retry recognises the same image")
}

@Test(.timeLimit(.minutes(2)))
func issue1107RetryKeepsLinesOrderAndCharacterBoxes() async throws {
    let inProcess = InProcess(error: purged), fresh = Fresh(mode: .lines(freshLines))
    let lines = try await retrying(inProcess, fresh).recogniseLines(image)
    #expect(same(lines, freshLines))
    #expect(inProcess.calls.all == ["recogniseLines"])
    #expect(fresh.calls.all == ["fresh"])
}

@Test(.timeLimit(.minutes(2)))
func issue1107ExplicitAndSelectOnImageGetTheRetriedResult() async throws {
    let explicitService = TextRecognitionService(onDevice: retrying(InProcess(error: purged), Fresh(mode: .lines(freshLines))))
    let explicit = try await explicitService.recognise(image, intent: .explicit)
    #expect(explicit.engine == .onDevice)
    #expect(explicit.text == "第一行 first\nsecond")
    #expect(explicit.characterCount == "第一行 first\nsecond".count)
    #expect(explicit.isEmpty == false)

    let selectService = TextRecognitionService(onDevice: retrying(InProcess(error: purged), Fresh(mode: .lines(freshLines))))
    let select = try await selectService.recognise(image, intent: .selectOnImage)
    #expect(select.engine == .onDevice)
    #expect(same(select.lines, freshLines))
    #expect(select.text == "第一行 first\nsecond")
}

@Test(.timeLimit(.minutes(2)))
func issue1107InProcessSuccessNeverStartsAProcessOrLogs() async throws {
    let inProcess = InProcess(), fresh = Fresh(mode: .lines(freshLines)), log = Calls()
    #expect(try await retrying(inProcess, fresh, log: log).recognise(image) == "in process")
    #expect(try await retrying(inProcess, fresh, log: log).recogniseLines(image).map(\.text) == ["in process"])
    #expect(fresh.calls.all.isEmpty)
    #expect(log.all.isEmpty)
}

// MARK: AC-2

@Test(.timeLimit(.minutes(2)), arguments: [TextRecognitionError.invalidImage, .cancelled])
func issue1107InvalidImageAndCancelledAreNeverRetried(expected: TextRecognitionError) async {
    let fresh = Fresh(mode: .lines(freshLines)), log = Calls()
    for lines in [false, true] {
        let wrapper = retrying(InProcess(error: expected), fresh, log: log)
        do throws(TextRecognitionError) {
            if lines { _ = try await wrapper.recogniseLines(image) } else { _ = try await wrapper.recognise(image) }
            Issue.record("expected \(expected)")
        } catch { #expect(error == expected) }
    }
    #expect(fresh.calls.all.isEmpty)
    #expect(log.all.isEmpty)
}

@Test(.timeLimit(.minutes(2)))
func issue1107EmptySuccessIsNeverRetried() async throws {
    let fresh = Fresh(mode: .lines(freshLines))
    let result = try await TextRecognitionService(onDevice: retrying(InProcess(text: ""), fresh)).recognise(image, intent: .explicit)
    #expect(result.isEmpty)
    #expect(result.text == "")
    let lines = try await retrying(InProcess(text: ""), fresh).recogniseLines(image)
    #expect(lines.isEmpty)
    #expect(fresh.calls.all.isEmpty)
}

// MARK: AC-3

@Test(.timeLimit(.minutes(2)), arguments: [
    FreshProcessFailure(stage: .connect, reason: .unavailable),
    FreshProcessFailure(stage: .connect, reason: .rejected),
    FreshProcessFailure(stage: .recognise, reason: .interrupted),
    FreshProcessFailure(stage: .recognise, reason: .recognitionFailed(domain: "com.apple.TextRecognition", code: 13)),
    FreshProcessFailure(stage: .recognise, reason: .invalidImage),
    FreshProcessFailure(stage: .reply, reason: .undecodable),
])
func issue1107RetryFailureReportsTheOriginalErrorOnce(failure: FreshProcessFailure) async {
    let original = TextRecognitionError.recognitionFailed(domain: "com.apple.Vision", code: 9)
    let fresh = Fresh(mode: .failure(failure))
    do throws(TextRecognitionError) {
        _ = try await retrying(InProcess(error: original), fresh).recognise(image)
        Issue.record("expected the original error")
    } catch { #expect(error == original) }
    do throws(TextRecognitionError) {
        _ = try await retrying(InProcess(error: original), fresh).recogniseLines(image)
        Issue.record("expected the original error")
    } catch { #expect(error == original) }
    #expect(fresh.calls.all == ["fresh", "fresh"], "one retry per run, never a second")
}

@Test(.timeLimit(.minutes(2)))
func issue1107TimeoutReportsTheOriginalErrorAndCancelsTheRetry() async {
    let fresh = Fresh(mode: .wait), log = Calls(), asked = Calls()
    let wrapper = retrying(InProcess(error: purged), fresh, log: log, sleep: { duration in
        asked.add("\(duration)")
        try await Task.sleep(for: .milliseconds(50))
    })
    do throws(TextRecognitionError) {
        _ = try await wrapper.recognise(image)
        Issue.record("expected the original error")
    } catch { #expect(error == purged) }
    #expect(asked.all == ["\(Duration.seconds(30))"], "the time limit is the injected 30 s")
    guard await waitFor({ !fresh.cancelled.all.isEmpty }) else { return }
    #expect(fresh.cancelled.all == ["cancelled"], "the retry is cancelled at the time limit")
    #expect(log.all.last == "onDevice retry=failed stage=timeout reason=timedOut")
    #expect(fresh.calls.all == ["fresh"])
}

@Test(.timeLimit(.minutes(2)))
func issue1107TimeoutDoesNotHangWhenTheRetryIgnoresCancellation() async {
    let wrapper = retrying(InProcess(error: purged), Fresh(mode: .waitIgnoringCancel), sleep: { _ in
        try await Task.sleep(for: .milliseconds(20))
    })
    do throws(TextRecognitionError) {
        _ = try await wrapper.recogniseLines(image)
        Issue.record("expected the original error")
    } catch { #expect(error == purged) }
}

// MARK: Cancellation and concurrency

@Test(.timeLimit(.minutes(2)))
func issue1107CancellingDuringTheRetryEndsTheRequest() async {
    let fresh = Fresh(mode: .wait), log = Calls()
    let wrapper = retrying(InProcess(error: purged), fresh, log: log)
    let run = Task { () throws(TextRecognitionError) -> String in try await wrapper.recognise(image) }
    guard await waitFor({ !fresh.calls.all.isEmpty }) else { return }
    #expect(fresh.calls.all == ["fresh"])
    run.cancel()
    let result = await run.result
    switch result {
    case .success: Issue.record("a cancelled run must not deliver text")
    case .failure(let error): #expect(error as? TextRecognitionError == .cancelled)
    }
    guard await waitFor({ !fresh.cancelled.all.isEmpty }) else { return }
    #expect(fresh.cancelled.all == ["cancelled"], "the retry's request ends")
    #expect(log.all.last == "onDevice retry=cancelled")
}

@Test(.timeLimit(.minutes(2)))
func issue1107TwoRunsAtOnceKeepTheirOwnRetries() async throws {
    let fresh = Fresh(mode: .echo)
    let wrapper = retrying(InProcess(error: purged), fresh)
    async let a = wrapper.recognise(Data("one".utf8))
    async let b = wrapper.recogniseLines(Data("two".utf8))
    let (textA, linesB) = try await (a, b)
    #expect(textA == "one")
    #expect(linesB.map(\.text) == ["two"])
    #expect(fresh.calls.all.count == 2)

    // Cancelling one run leaves the other's request alone.
    let slow = Fresh(mode: .wait)
    let both = retrying(InProcess(error: purged), slow)
    let cancelled = Task { () throws(TextRecognitionError) -> String in try await both.recognise(image) }
    let kept = Task { () throws(TextRecognitionError) -> String in try await both.recognise(image) }
    guard await waitFor({ slow.calls.all.count >= 2 }) else { return }
    cancelled.cancel()
    _ = await cancelled.result
    guard await waitFor({ !slow.cancelled.all.isEmpty }) else { return }
    #expect(slow.cancelled.all.count == 1, "only the cancelled run's request ends")
    kept.cancel()
    _ = await kept.result
}

// MARK: AC-4

@Test(.timeLimit(.minutes(2)))
func issue1107BaiduErrorThenInProcessFailureStillGivesOnDeviceText() async throws {
    struct Settings: CloudRecognitionSettings {
        func options() async -> CloudRecognitionOptions { .init(enabled: true, consent: .granted, online: true) }
    }
    struct Keys: CloudCredentialStore {
        func credentials() async -> CloudCredentials? { .init(apiKey: "k", secretKey: "s") }
    }
    struct Cloud: CloudTextRecognitionProviding {
        func recognise(_ image: Data, credentials: CloudCredentials) async throws(TextRecognitionError) -> String {
            throw .cloudQuota
        }
    }
    let outcomes = Calls()
    let service = TextRecognitionService(onDevice: retrying(InProcess(error: purged), Fresh(mode: .lines(freshLines))),
                                         settings: Settings(), credentialStore: Keys(), cloud: Cloud(),
                                         report: { outcomes.add($0.logMessage) })
    let result = try await service.recognise(image, intent: .explicit)
    #expect(result.engine == .onDevice)
    #expect(result.fallbackReason == .quota)
    #expect(result.text == "第一行 first\nsecond")
    #expect(outcomes.all == ["engine=onDevice fallback=quota error=cloudQuota"])
}

// MARK: AC-6

@Test(.timeLimit(.minutes(2)))
func issue1107LogsTheFailureAndTheRetryOutcomeOnce() async throws {
    let ok = Calls()
    _ = try await retrying(InProcess(error: purged), Fresh(mode: .lines(freshLines)), log: ok).recognise(image)
    #expect(ok.all == ["onDevice inProcess=failed domain=com.apple.TextRecognition code=13", "onDevice retry=ok"])

    let failed = Calls()
    _ = try? await retrying(InProcess(error: purged), Fresh(mode: .failure(.init(stage: .connect, reason: .unavailable))),
                            log: failed).recogniseLines(image)
    #expect(failed.all == ["onDevice inProcess=failed domain=com.apple.TextRecognition code=13",
                           "onDevice retry=failed stage=connect reason=unavailable"])
    for message in ok.all + failed.all {
        #expect(!message.contains("第一行") && !message.contains("second") && !message.contains("image-bytes"))
    }
}

@Test func issue1107LogMessageBuilder() {
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "com.apple.TextRecognition", code: 13)
            == "onDevice inProcess=failed domain=com.apple.TextRecognition code=13")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "NSCocoaErrorDomain", code: -1)
            == "onDevice inProcess=failed domain=NSCocoaErrorDomain code=-1")
    #expect(OnDeviceRecognitionLog.retrySucceeded == "onDevice retry=ok")
    #expect(OnDeviceRecognitionLog.retryCancelled == "onDevice retry=cancelled")
    let cases: [(FreshProcessFailure, String)] = [
        (.init(stage: .connect, reason: .unavailable), "stage=connect reason=unavailable"),
        (.init(stage: .connect, reason: .rejected), "stage=connect reason=rejected"),
        (.init(stage: .recognise, reason: .interrupted), "stage=recognise reason=interrupted"),
        (.init(stage: .recognise, reason: .cancelled), "stage=recognise reason=cancelled"),
        (.init(stage: .recognise, reason: .invalidImage), "stage=recognise reason=invalidImage"),
        (.init(stage: .recognise, reason: .recognitionFailed(domain: "com.apple.Vision", code: 9)),
         "stage=recognise reason=recognitionFailed domain=com.apple.Vision code=9"),
        (.init(stage: .reply, reason: .undecodable), "stage=reply reason=undecodable"),
        (.init(stage: .timeout, reason: .timedOut), "stage=timeout reason=timedOut"),
    ]
    for (failure, tail) in cases {
        #expect(OnDeviceRecognitionLog.retryFailed(failure) == "onDevice retry=failed " + tail)
    }
    // A domain is an identifier (letters, digits, dot, dash, underscore; at most 64); anything else — a path, text, a
    // newline — is logged as "other" and never reaches the log.
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "TextRecognition.CRImageReaderError", code: 1)
            == "onDevice inProcess=failed domain=TextRecognition.CRImageReaderError code=1")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "/Users/someone/secret text.png", code: 1)
            == "onDevice inProcess=failed domain=other code=1")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "a\nb", code: 1) == "onDevice inProcess=failed domain=other code=1")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: "", code: 1) == "onDevice inProcess=failed domain=other code=1")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: String(repeating: "a", count: 64), code: 1)
            == "onDevice inProcess=failed domain=\(String(repeating: "a", count: 64)) code=1")
    #expect(OnDeviceRecognitionLog.inProcessFailed(domain: String(repeating: "a", count: 65), code: 1)
            == "onDevice inProcess=failed domain=other code=1")
    #expect(OnDeviceRecognitionLog.retryFailed(.init(stage: .recognise, reason: .recognitionFailed(domain: "x y", code: 2)))
            == "onDevice retry=failed stage=recognise reason=recognitionFailed domain=other code=2")
}
