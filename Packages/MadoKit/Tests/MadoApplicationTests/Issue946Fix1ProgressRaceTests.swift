import Foundation
import Testing
@testable import MadoApplication

private actor DeferredOfflineTransport946: HTTPTransport {
    let code: URLError.Code
    private var progress: (@Sendable () -> Void)?
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var failureWaiter: CheckedContinuation<Void, Never>?

    init(_ code: URLError.Code) { self.code = code }

    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        throw URLError(code)
    }

    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void,
              onBodySent: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        await onStart()
        onLoad()
        progress = onBodySent
        entryWaiter?.resume()
        entryWaiter = nil
        await withCheckedContinuation { failureWaiter = $0 }
        throw URLError(code)
    }

    func waitForEntry() async {
        if progress != nil { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func progressCallback() -> (@Sendable () -> Void)? { progress }
    func fail() { failureWaiter?.resume(); failureWaiter = nil }
}

private func awaitSignal946(_ signal: DispatchSemaphore) async {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            signal.wait()
            continuation.resume()
        }
    }
}

@Test(.timeLimit(.minutes(2)))
func issue946Fix1ProgressAndErrorOrderSelectsOfflineWording() async throws {
    let settings = FakeTableSettings869()
    let keys = FakeTableKeys869()
    let image = makePNG869(4, 3)

    let before = DeferredOfflineTransport946(.notConnectedToInternet)
    let beforeRun = Task { await TableRecognitionService(settings: settings, credentials: keys, transport: before,
                                                         report: { _ in }).recognise(image) }
    await before.waitForEntry()
    let beforeProgress = try #require(await before.progressCallback())
    beforeProgress()
    await before.fail()
    #expect(await beforeRun.value == .failed(.offlineAfterStart), "progress completed before the error")

    let after = DeferredOfflineTransport946(.notConnectedToInternet)
    let afterRun = Task { await TableRecognitionService(settings: settings, credentials: keys, transport: after,
                                                        report: { _ in }).recognise(image) }
    await after.waitForEntry()
    let afterProgress = try #require(await after.progressCallback())
    await after.fail()
    #expect(await afterRun.value == .failed(.offline), "classification ran before any reported progress")
    afterProgress()
    #expect(await afterRun.value == .failed(.offline), "a later callback cannot revise the returned result")

    let overlapping = DeferredOfflineTransport946(.dataNotAllowed)
    let progressEntered = DispatchSemaphore(value: 0)
    let releaseProgress = DispatchSemaphore(value: 0)
    let progressFinished = DispatchSemaphore(value: 0)
    let overlappingRun = Task {
        await TableRecognitionService(settings: settings, credentials: keys, transport: overlapping,
                                      report: { _ in }).recognise(image, willSend: {}, loading: {
            progressEntered.signal()
            releaseProgress.wait()
        })
    }
    await overlapping.waitForEntry()
    let callback = try #require(await overlapping.progressCallback())
    DispatchQueue.global().async { callback(); progressFinished.signal() }
    await awaitSignal946(progressEntered)
    await overlapping.fail()
    let result = await overlappingRun.value
    releaseProgress.signal()
    await awaitSignal946(progressFinished)
    #expect(result == .failed(.offlineAfterStart), "the flag is set before the UI callback finishes")
}
