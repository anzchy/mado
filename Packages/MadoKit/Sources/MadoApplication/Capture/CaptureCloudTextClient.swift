import Foundation

public enum CaptureCloudTextAttempt: Equatable, Sendable {
    case cloud(String)
    case onDevice(CloudFallbackReason?)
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
    private let poll: @Sendable () async -> Void

    public init(store: (any CaptureTextHandoffPort)?, mayUseCloud: @escaping @Sendable () -> Bool,
                wake: @escaping @Sendable () async throws -> Void,
                postRequest: @escaping @Sendable () -> Void,
                postWithdraw: @escaping @Sendable () -> Void,
                now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                poll: @escaping @Sendable () async -> Void) {
        self.store = store; self.mayUseCloud = mayUseCloud; self.wake = wake
        self.postRequest = postRequest; self.postWithdraw = postWithdraw
        self.now = now; self.continuousTime = continuousTime; self.poll = poll
    }

    private actor LaunchStatus {
        var failed = false
        func markFailed() { failed = true }
    }

    public func recognise(_ png: Data, selectedAt: TimeInterval) async -> CaptureCloudTextAttempt {
        guard mayUseCloud() else { return .onDevice(nil) }
        guard let store, !png.isEmpty else { return .onDevice(.failure) }
        let current = continuousTime()
        guard selectedAt.isFinite, current.isFinite, current >= selectedAt else { return .onDevice(.timeout) }
        let deadline = selectedAt + CaptureTextHandoff.timeout
        guard current < deadline else { return .onDevice(.timeout) }
        let request = CaptureTextRequest(createdAt: now(), deadline: deadline, png: png)
        let written = await Task.detached { store.writeRequest(request) }.value
        guard written else { return .onDevice(.failure) }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(CaptureTextHandoff.freshness))
            store.sweep(now: now())
        }
        let withdraw: @Sendable () -> Void = {
            store.withdraw(request.nonce, now: now())
            postWithdraw()
        }
        return await withTaskCancellationHandler {
            if Task.isCancelled { withdraw(); return .onDevice(nil) }
            let afterWrite = continuousTime()
            if !afterWrite.isFinite || afterWrite < selectedAt || afterWrite >= deadline {
                withdraw(); return .onDevice(.timeout)
            }
            postRequest()
            let launch = LaunchStatus()
            let waking = Task {
                do { try await wake() }
                catch { await launch.markFailed() }
            }
            defer { waking.cancel() }
            while true {
                if Task.isCancelled { withdraw(); return .onDevice(nil) }
                let time = continuousTime()
                if !time.isFinite || time < selectedAt || time >= deadline {
                    withdraw(); return .onDevice(.timeout)
                }
                let reply = await Task.detached(operation: {
                    store.takeReply(nonce: request.nonce, now: now(), continuousTime: time)
                }).value
                if Task.isCancelled { withdraw(); return .onDevice(nil) }
                let afterTake = continuousTime()
                if !afterTake.isFinite || afterTake < selectedAt || afterTake >= deadline {
                    withdraw(); return .onDevice(.timeout)
                }
                if let reply {
                    switch reply.outcome {
                    case .text(let text): return .cloud(text)
                    case .failure(let reason): return .onDevice(reason)
                    case .refused: return .onDevice(nil)
                    }
                }
                if await launch.failed {
                    if Task.isCancelled { withdraw(); return .onDevice(nil) }
                    if continuousTime() >= deadline { withdraw(); return .onDevice(.timeout) }
                    withdraw(); return .onDevice(.failure)
                }
                await poll()
            }
        } onCancel: { withdraw() }
    }
}
