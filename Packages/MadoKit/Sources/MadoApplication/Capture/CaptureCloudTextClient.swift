import Foundation

public enum CaptureCloudTextAttempt: Equatable, Sendable {
    case cloud(String)
    case onDevice(CloudFallbackReason?)
}

/// Cancellation callbacks enqueue the file claim without waiting on the caller's actor. Quit drains these jobs.
public final class CaptureTextWithdrawalQueue: @unchecked Sendable {
    private actor StartGate {
        private var opened = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func open() {
            opened = true
            waiter?.resume()
            waiter = nil
        }
    }
    public static let shared = CaptureTextWithdrawalQueue()
    private let lock = NSLock()
    private var pending: [UUID: Task<Void, Never>] = [:]
    public init() {}

    @discardableResult public func enqueue(_ body: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        let id = UUID()
        let ready = StartGate()
        let task = Task.detached(priority: .utility) { [weak self] in
            await ready.wait()
            body()
            self?.complete(id)
        }
        lock.withLock { pending[id] = task }
        Task { await ready.open() }
        return task
    }

    private func complete(_ id: UUID) { lock.withLock { pending[id] = nil } }

    public func drain() async {
        let tasks = lock.withLock { Array(pending.values) }
        for task in tasks { await task.value }
    }

    public func trackWrite(_ task: Task<Bool, Never>) {
        let id = UUID()
        lock.lock()
        let waiter = Task.detached(priority: .high) { [weak self] in
            _ = await task.value
            self?.complete(id)
        }
        pending[id] = waiter
        lock.unlock()
    }
}

public enum CaptureTextQuitDrain {
    private final class FinishGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func finish() {
            let finished = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                let value = continuation
                continuation = nil
                return value
            }
            finished?.resume()
        }
    }

    public static func wait(atMost seconds: TimeInterval, queue: CaptureTextWithdrawalQueue) async {
        await withCheckedContinuation { continuation in
            let gate = FinishGate(continuation)
            Task.detached(priority: .high) { await queue.drain(); gate.finish() }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
                gate.finish()
            }
        }
    }
}

/// The helper's bounded wait. The caller runs On-device Recognition after an onDevice answer.
public struct CaptureCloudTextClient: Sendable {
    private let store: (any CaptureTextHandoffPort)?
    private let mayUseCloud: @Sendable () -> Bool
    private let wake: @Sendable () async throws -> Void
    private let postRequest: @Sendable () -> Void
    private let postWithdraw: @Sendable () -> Void
    private let now: @Sendable () -> Date
    private let continuousTime: @Sendable () -> TimeInterval
    private let suspendingTime: @Sendable () -> TimeInterval
    private let poll: @Sendable () async -> Void

    public init(store: (any CaptureTextHandoffPort)?, mayUseCloud: @escaping @Sendable () -> Bool,
                wake: @escaping @Sendable () async throws -> Void,
                postRequest: @escaping @Sendable () -> Void,
                postWithdraw: @escaping @Sendable () -> Void,
                now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                suspendingTime: @escaping @Sendable () -> TimeInterval = CaptureSuspendingClock.seconds,
                poll: @escaping @Sendable () async -> Void) {
        self.store = store; self.mayUseCloud = mayUseCloud; self.wake = wake
        self.postRequest = postRequest; self.postWithdraw = postWithdraw
        self.now = now; self.continuousTime = continuousTime; self.suspendingTime = suspendingTime
        self.poll = poll
    }

    private actor LaunchStatus {
        var failed = false
        func markFailed() { failed = true }
    }

    public func recognise(_ png: Data, selectedAt: TimeInterval,
                          frontApp: CaptureTableRequest.FrontApp? = nil,
                          observeAsking: @escaping @Sendable (Bool) async -> Void = { _ in }) async -> CaptureCloudTextAttempt {
        guard mayUseCloud() else { return .onDevice(nil) }
        guard let store, !png.isEmpty else { return .onDevice(.failure) }
        let current = continuousTime()
        guard selectedAt.isFinite, current.isFinite, current >= selectedAt else { return .onDevice(.timeout) }
        let deadline = selectedAt + CaptureTextHandoff.timeout
        guard current < deadline else { return .onDevice(.timeout) }
        let request = CaptureTextRequest(createdAt: now(), deadline: deadline, png: png, frontApp: frontApp)
        let withdraw: @Sendable () -> Task<Void, Never> = {
            CaptureTextWithdrawalQueue.shared.enqueue {
                store.withdraw(request.nonce, now: now())
                postWithdraw()
            }
        }
        let writeTask = Task.detached { store.writeRequest(request) }
        CaptureTextWithdrawalQueue.shared.trackWrite(writeTask)
        let written = await withTaskCancellationHandler {
            await writeTask.value
        } onCancel: { _ = withdraw() }
        if Task.isCancelled { await withdraw().value; return .onDevice(nil) }
        let afterWrite = continuousTime()
        if !afterWrite.isFinite || afterWrite < selectedAt || afterWrite >= deadline {
            await withdraw().value; return .onDevice(.timeout)
        }
        guard written else { return .onDevice(.failure) }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(CaptureTextHandoff.freshness))
            store.sweep(now: now())
        }
        return await withTaskCancellationHandler {
            if Task.isCancelled { await withdraw().value; return .onDevice(nil) }
            postRequest()
            let launch = LaunchStatus()
            let waking = Task {
                do { try await wake() }
                catch { await launch.markFailed() }
            }
            defer { waking.cancel() }
            let notice = store as? any CaptureTextNoticePort
            var activeDeadline = deadline
            var sawAsking = false
            var reportingAsking = false
            var lastBeat: UInt64?
            var lastProgressAt: TimeInterval?
            while true {
                if Task.isCancelled { await withdraw().value; return .onDevice(nil) }
                let time = continuousTime()
                let progress = await Task.detached(operation: { notice?.noticeState(nonce: request.nonce) }).value
                switch progress {
                case .asking:
                    sawAsking = true
                    if !reportingAsking {
                        reportingAsking = true
                        await observeAsking(true)
                    }
                    let beat = await Task.detached(operation: { notice?.noticeBeat(nonce: request.nonce) }).value
                    let awake = suspendingTime()
                    guard awake.isFinite, awake >= 0 else {
                        await withdraw().value; return .onDevice(nil)
                    }
                    if let previous = lastProgressAt {
                        guard awake >= previous else {
                            await withdraw().value; return .onDevice(nil)
                        }
                        if let beat, beat != lastBeat {
                            lastBeat = beat
                            lastProgressAt = awake
                        } else if awake - previous >= CaptureTextHandoff.timeout {
                            await withdraw().value; return .onDevice(nil)
                        }
                    } else {
                        lastBeat = beat
                        lastProgressAt = awake
                    }
                    let alive = await Task.detached(operation: { notice?.noticeOwnerAlive() == true }).value
                    if !alive {
                        let latest = await Task.detached(operation: { notice?.noticeState(nonce: request.nonce) }).value
                        if case .resumed = latest { continue }
                        await observeAsking(false)
                        await withdraw().value
                        return .onDevice(nil)
                    }
                    await poll()
                    continue
                case .resumed(let createdAt, let newDeadline):
                    if reportingAsking {
                        reportingAsking = false
                        await observeAsking(false)
                    }
                    guard CaptureTextHandoff.isCurrent(createdAt: createdAt, deadline: newDeadline,
                                                       now: now(), continuousTime: time) else {
                        await withdraw().value; return .onDevice(.timeout)
                    }
                    activeDeadline = newDeadline
                case nil:
                    if sawAsking {
                        if reportingAsking { await observeAsking(false) }
                        await withdraw().value
                        return .onDevice(nil)
                    }
                }
                if !time.isFinite || time < selectedAt || time >= activeDeadline {
                    await withdraw().value; return .onDevice(.timeout)
                }
                let reply = await Task.detached(operation: {
                    store.takeReply(nonce: request.nonce, now: now(), continuousTime: time)
                }).value
                if Task.isCancelled { await withdraw().value; return .onDevice(nil) }
                let afterTake = continuousTime()
                if !afterTake.isFinite || afterTake < selectedAt || afterTake >= activeDeadline {
                    await withdraw().value; return .onDevice(.timeout)
                }
                if let reply {
                    switch reply.outcome {
                    case .text(let text): return .cloud(text)
                    case .failure(let reason): return .onDevice(reason)
                    case .refused: return .onDevice(nil)
                    }
                }
                if await launch.failed {
                    if Task.isCancelled { await withdraw().value; return .onDevice(nil) }
                    if continuousTime() >= activeDeadline { await withdraw().value; return .onDevice(.timeout) }
                    await withdraw().value; return .onDevice(.failure)
                }
                await poll()
            }
        } onCancel: { _ = withdraw() }
    }
}
