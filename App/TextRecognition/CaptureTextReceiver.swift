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
        shared.receive()
    }

    func receive() {
        guard let store else { return }
        guard let request = store.takeRequest(now: now(), continuousTime: continuousTime()) else { return }
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(CaptureTextHandoff.freshness))
            store.sweep(now: Date())
        }
        let policy = CaptureCloudTextPolicy(preferences: CloudRecognitionAppServices.preferences,
            credentials: CloudRecognitionAppServices.keys, reachability: CloudRecognitionAppServices.reachability,
            cloud: CloudRecognitionAppServices.cloud, now: now, continuousTime: continuousTime,
            isWithdrawn: { store.isWithdrawn($0) })
        let deadlineTask = Task { [weak self] in
            guard let self else { return }
            while self.running[request.nonce] == nil {
                guard !Task.isCancelled else { return }
                await Task.yield()
            }
            let remaining = max(0, request.deadline - self.continuousTime())
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self.running[request.nonce]?.cancel()
        }
        running[request.nonce] = Task { [weak self] in
            defer { deadlineTask.cancel(); self?.running[request.nonce] = nil }
            guard let self, let outcome = await policy.recognise(request), !Task.isCancelled else { return }
            let reply = CaptureTextReply(nonce: request.nonce, createdAt: request.createdAt,
                                         deadline: request.deadline, outcome: outcome)
            if store.writeReply(reply, now: now(), continuousTime: continuousTime()) {
                let kind: String = switch outcome {
                case .text: "cloud"
                case .refused: "refused"
                case .failure(let reason): "failure.\(String(describing: reason))"
                }
                Self.logger.notice("capture text outcome=\(kind, privacy: .public)")
                postReply()
            }
        }
    }

    func cancelWithdrawn() {
        guard let store else { return }
        for (nonce, task) in running {
            guard store.isWithdrawn(nonce) else { continue }
            task.cancel()
        }
    }
}
