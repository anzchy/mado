import AppKit
import MadoApplication
import MadoInfrastructure
import os

/// Mado's only Capture Text upload path. Every process races to claim one request; the store serves it once.
@MainActor final class CaptureTextReceiver {
    static let shared = CaptureTextReceiver()
    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    var store: (any CaptureTextHandoffPort)? = FileCaptureTextHandoff.shared()
    var now: @Sendable () -> Date = Date.init
    var continuousTime: @Sendable () -> TimeInterval = CaptureContinuousClock.seconds
    var postReply: () -> Void = {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(CaptureBarIdentity.textReplyNotification as CFString), nil, nil, true)
    }
    private var running: [UUID: Task<Void, Never>] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]

    private static let bridge: Void = {
        for name in [CaptureBarIdentity.textRequestNotification, CaptureBarIdentity.textWithdrawNotification] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                guard let name else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if name.rawValue as String == CaptureBarIdentity.textWithdrawNotification {
                            shared.cancelWithdrawn()
                        } else { shared.receive() }
                    }
                }
            }, name as CFString, nil, .deliverImmediately)
        }
    }()

    static func start() {
        _ = bridge
        if let store = shared.store {
            let now = shared.now
            Task.detached(priority: .utility) { store.sweep(now: now()) }
        }
        shared.receive()
    }

    func receive() {
        guard let store else { return }
        let now = now, continuousTime = continuousTime
        Task.detached(priority: .utility) { [weak self] in
            guard let request = store.takeRequest(now: now(), continuousTime: continuousTime()) else { return }
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .seconds(CaptureTextHandoff.freshness))
                store.sweep(now: now())
            }
            await self?.start(request, store: store, now: now, continuousTime: continuousTime)
        }
    }

    private func start(_ request: CaptureTextRequest, store: any CaptureTextHandoffPort,
                       now: @escaping @Sendable () -> Date,
                       continuousTime: @escaping @Sendable () -> TimeInterval) {
        let policy = CaptureCloudTextPolicy(preferences: CloudRecognitionAppServices.preferences,
            credentials: CloudRecognitionAppServices.keys, reachability: CloudRecognitionAppServices.reachability,
            cloud: CloudRecognitionAppServices.cloud, now: now, continuousTime: continuousTime,
            isWithdrawn: { store.isWithdrawn($0) })
        running[request.nonce] = Task.detached(priority: .utility) { [weak self] in
            if let outcome = await policy.recognise(request), !Task.isCancelled {
                let reply = CaptureTextReply(nonce: request.nonce, createdAt: request.createdAt,
                                             deadline: request.deadline, outcome: outcome)
                if store.writeReply(reply, now: now(), continuousTime: continuousTime()), !Task.isCancelled {
                    let kind: String = switch outcome {
                    case .text: "cloud"
                    case .refused: "refused"
                    case .failure(let reason): "failure.\(String(describing: reason))"
                    }
                    await self?.notifyReply(kind: kind)
                }
            }
            await self?.finish(request.nonce)
        }
        timers[request.nonce] = Task { [weak self] in
            let remaining = max(0, request.deadline - continuousTime())
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.running[request.nonce]?.cancel()
        }
        // A withdrawal notification can arrive while the detached claim is waiting for the lock.
        cancelWithdrawn()
    }

    private func notifyReply(kind: String) {
        Self.logger.notice("capture text outcome=\(kind, privacy: .public)")
        postReply()
    }

    private func finish(_ nonce: UUID) {
        timers.removeValue(forKey: nonce)?.cancel()
        running.removeValue(forKey: nonce)
    }

    private func cancel(_ nonce: UUID) {
        running[nonce]?.cancel()
    }

    func cancelWithdrawn() {
        guard let store else { return }
        let nonces = Array(running.keys)
        Task.detached(priority: .utility) { [weak self] in
            for nonce in nonces {
                if store.isWithdrawn(nonce) { await self?.cancel(nonce) }
            }
        }
    }
}
