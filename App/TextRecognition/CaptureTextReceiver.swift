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
    /// Posted on the main thread after the Capture notice's answer is stored or rolled back (#1295).
    nonisolated static let captureAnswerDidChange = Notification.Name("io.github.anzchy.mado.capture.answerDidChange")

    /// The consent coordinator's change hook, called right after it stores or rolls back the answer: the helper's
    /// advisory state, then one signal for an open Settings page (#1295).
    nonisolated static func consentDidChange(
        refreshAvailability: @Sendable () async -> Void = { await CloudRecognitionAppServices.refreshCaptureAvailability() }
    ) async {
        await refreshAvailability()
        await MainActor.run { NotificationCenter.default.post(name: captureAnswerDidChange, object: nil) }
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
                       continuousTime: @escaping @Sendable () -> TimeInterval) async {
        // A later Capture replaces the earlier notice before it tries to acquire the notice lease.
        let previous = running.filter { $0.key != request.nonce }
        for (nonce, task) in previous {
            let mayHoldNoticeLease = timers[nonce] == nil
            cancel(nonce)
            if mayHoldNoticeLease { await task.value }
        }
        running[request.nonce] = Task.detached(priority: .utility) { [weak self] in
            var active = request
            var outcome: CaptureTextReplyOutcome?
            if let notice = store as? any CaptureTextNoticePort {
                let coordinator = CaptureConsentCoordinator(preferences: CloudRecognitionAppServices.preferences,
                    credentials: CloudRecognitionAppServices.keys, notice: notice, now: now,
                    continuousTime: continuousTime,
                    present: { nonce in
                        let front = await MainActor.run { request.frontApp.flatMap(FrontApps.resolve) }
                        return await CaptureConsentNotice.shared.present(nonce: nonce, handedOffFront: front,
                            beat: {
                                Task.detached(priority: .utility) { _ = notice.advanceNoticeBeat(nonce: nonce) }
                            })
                    },
                    didChange: { await CaptureTextReceiver.consentDidChange() },
                    isWithdrawn: { store.isWithdrawn($0) })
                switch await coordinator.prepare(request) {
                case .ready(let accepted):
                    active = accepted
                    await self?.armTimer(request.nonce, deadline: accepted.deadline, continuousTime: continuousTime)
                    let policy = CaptureCloudTextPolicy(preferences: CloudRecognitionAppServices.preferences,
                        credentials: CloudRecognitionAppServices.keys,
                        reachability: CloudRecognitionAppServices.reachability,
                        cloud: CloudRecognitionAppServices.cloud, now: now, continuousTime: continuousTime,
                        isWithdrawn: { store.isWithdrawn($0) })
                    outcome = await policy.recognise(active)
                case .refused: outcome = .refused
                }
            } else { outcome = .refused }
            if let outcome, !Task.isCancelled {
                let reply = CaptureTextReply(nonce: active.nonce, createdAt: active.createdAt,
                                             deadline: active.deadline, outcome: outcome)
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
        // A withdrawal notification can arrive while the detached claim is waiting for the lock.
        cancelWithdrawn()
    }

    private func armTimer(_ nonce: UUID, deadline: TimeInterval,
                          continuousTime: @escaping @Sendable () -> TimeInterval) {
        timers[nonce] = Task { [weak self] in
            let remaining = max(0, deadline - continuousTime())
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.running[nonce]?.cancel()
        }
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
        CaptureConsentNotice.shared.dismiss(nonce: nonce)
    }

    func stopForTermination() {
        let nonces = Array(running.keys)
        for nonce in nonces {
            running[nonce]?.cancel()
            timers.removeValue(forKey: nonce)?.cancel()
            (store as? any CaptureTextNoticePort)?.clearNotice(nonce: nonce)
            CaptureConsentNotice.shared.dismiss(nonce: nonce)
        }
        running.removeAll()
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
