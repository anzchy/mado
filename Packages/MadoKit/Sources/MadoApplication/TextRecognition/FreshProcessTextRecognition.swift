import Foundation

private func defaultRetrySleep(_ duration: Duration) async throws {
    try await Task.sleep(for: duration)
}

/// Where a fresh-process retry stopped (#1107).
public enum FreshProcessStage: String, Sendable, Equatable {
    /// No fresh process took the request.
    case connect
    /// The process took the request but gave no text.
    case recognise
    /// The reply could not be read.
    case reply
    /// The time limit ran out.
    case timeout
}

/// Why a fresh-process retry gave no text. Carries no text, image data, size or path.
public enum FreshProcessReason: Sendable, Equatable {
    case unavailable
    case rejected
    case interrupted
    case cancelled
    case invalidImage
    case recognitionFailed(domain: String, code: Int)
    case undecodable
    case timedOut
}

public struct FreshProcessFailure: Error, Sendable, Equatable {
    public let stage: FreshProcessStage
    public let reason: FreshProcessReason
    public init(stage: FreshProcessStage, reason: FreshProcessReason) {
        self.stage = stage; self.reason = reason
    }
}

/// Recognises one image outside the running process, never in a process whose recogniser has failed (#1107, ADR-0024).
public protocol FreshProcessTextRecognising: Sendable {
    func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine]
}

/// The public log lines of On-device Recognition (#1107): never text, image data, size, path or file name.
public enum OnDeviceRecognitionLog {
    public static func inProcessFailed(domain: String, code: Int) -> String {
        "onDevice inProcess=failed domain=\(safe(domain)) code=\(code)"
    }
    public static var retrySucceeded: String { "onDevice retry=ok" }
    public static var retryCancelled: String { "onDevice retry=cancelled" }
    public static func retryFailed(_ failure: FreshProcessFailure) -> String {
        "onDevice retry=failed stage=\(failure.stage.rawValue) reason=\(name(failure.reason))"
    }

    private static func name(_ reason: FreshProcessReason) -> String {
        switch reason {
        case .unavailable: "unavailable"
        case .rejected: "rejected"
        case .interrupted: "interrupted"
        case .cancelled: "cancelled"
        case .invalidImage: "invalidImage"
        case .recognitionFailed(let domain, let code): "recognitionFailed domain=\(safe(domain)) code=\(code)"
        case .undecodable: "undecodable"
        case .timedOut: "timedOut"
        }
    }

    /// An error domain is an identifier; anything else (a path, text, a newline) is logged as "other".
    private static func safe(_ domain: String) -> String {
        let allowed = domain.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || ".-_".unicodeScalars.contains(scalar))
        }
        return allowed && (1...64).contains(domain.unicodeScalars.count) ? domain : "other"
    }
}

/// On-device Recognition that, when the running process's recogniser fails, recognises the same image once in a fresh
/// process (#1107, ADR-0024). The in-process path runs first and is unchanged. Only `.recognitionFailed` is retried; a
/// failed, timed-out or crashed retry reports the original error, and a cancelled run reports `.cancelled`.
public struct FreshProcessRetryingTextRecognition: OnDeviceTextRecognitionProviding {
    private let inProcess: any OnDeviceTextRecognitionProviding
    private let freshProcess: any FreshProcessTextRecognising
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let log: @Sendable (String) -> Void

    public init(inProcess: any OnDeviceTextRecognitionProviding, freshProcess: any FreshProcessTextRecognising,
                timeout: Duration = .seconds(30),
                sleep: (@Sendable (Duration) async throws -> Void)? = nil,
                log: @escaping @Sendable (String) -> Void) {
        self.inProcess = inProcess; self.freshProcess = freshProcess
        self.timeout = timeout; self.sleep = sleep ?? defaultRetrySleep; self.log = log
    }

    public func recognise(_ image: Data) async throws(TextRecognitionError) -> String {
        do {
            return try await inProcess.recognise(image)
        } catch {
            return try await retry(image, after: error).map(\.text).joined(separator: "\n")
        }
    }

    public func recogniseLines(_ image: Data) async throws(TextRecognitionError) -> [TextRecognitionLine] {
        do {
            return try await inProcess.recogniseLines(image)
        } catch {
            return try await retry(image, after: error)
        }
    }

    private func retry(_ image: Data, after error: TextRecognitionError) async throws(TextRecognitionError)
        -> [TextRecognitionLine] {
        guard case .recognitionFailed(let domain, let code) = error, !Task.isCancelled else { throw error }
        log(OnDeviceRecognitionLog.inProcessFailed(domain: domain, code: code))
        let outcome = await race(image)
        if Task.isCancelled {
            log(OnDeviceRecognitionLog.retryCancelled)
            throw .cancelled
        }
        switch outcome {
        case .lines(let lines):
            log(OnDeviceRecognitionLog.retrySucceeded)
            return lines
        case .failed(let failure):
            log(OnDeviceRecognitionLog.retryFailed(failure))
            throw error
        }
    }

    /// The retry against its time limit; whichever ends first decides. The worker is cancelled when the limit or caller
    /// wins; the short-lived timer may finish after an early answer. Neither is awaited, so an uncooperative port
    /// cannot hold the run.
    private func race(_ image: Data) async -> RetryOutcome {
        let once = OnceOutcome()
        let fresh = freshProcess, sleep = sleep, timeout = timeout
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<RetryOutcome, Never>) in
                once.attach(done)
                let worker = Task.detached {
                    do throws(FreshProcessFailure) {
                        once.resume(.lines(try await fresh.recogniseLines(image)))
                    } catch {
                        once.resume(.failed(error))
                    }
                }
                _ = Task.detached {
                    do {
                        try await sleep(timeout)
                        once.resume(.failed(FreshProcessFailure(stage: .timeout, reason: .timedOut)))
                    } catch {}
                }
                once.onEnd {
                    // A worker can win synchronously. Cancel outside its task's allocator frame. Cancelling a timer
                    // whose sleep has not started aborts in this Swift runtime, so let its bounded sleep finish.
                    DispatchQueue.global().async { worker.cancel() }
                }
            }
        } onCancel: {
            once.resume(.failed(FreshProcessFailure(stage: .recognise, reason: .cancelled)))
        }
    }
}

enum RetryOutcome: Sendable {
    case lines([TextRecognitionLine])
    case failed(FreshProcessFailure)
}

/// Delivers the first outcome once, whichever of the retry, the time limit or cancellation comes first.
final class OnceOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RetryOutcome, Never>?
    private var outcome: RetryOutcome?
    private var delivered = false
    private var ended: (() -> Void)?

    func attach(_ continuation: CheckedContinuation<RetryOutcome, Never>) {
        lock.lock()
        if let outcome, !delivered {
            delivered = true
            lock.unlock()
            continuation.resume(returning: outcome)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: RetryOutcome) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = value
        let waiting = continuation, end = ended
        continuation = nil; ended = nil
        if waiting != nil { delivered = true }
        lock.unlock()
        end?()
        waiting?.resume(returning: value)
    }

    /// Runs `action` when the outcome is known, at once if it already is.
    func onEnd(_ action: @escaping () -> Void) {
        lock.lock()
        if outcome != nil { lock.unlock(); action(); return }
        ended = action
        lock.unlock()
    }
}
