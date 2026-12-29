import Foundation
import MadoApplication
import MadoInfrastructure
import os

/// Capture Text stays in the helper until the cloud attempt ends. The fallback is the same recovering Vision service
/// the helper already used; its time is outside the ten-second Baidu limit.
struct CaptureTextSender: Sendable {
    private let client: CaptureCloudTextClient
    private let onDevice: @Sendable (Data) async throws -> TextRecognitionResult
    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")

    init(client: CaptureCloudTextClient,
         onDevice: @escaping @Sendable (Data) async throws -> TextRecognitionResult) {
        self.client = client
        self.onDevice = onDevice
    }

    @MainActor static func live(mado: CaptureMadoLauncher) -> CaptureTextSender {
        let store = FileCaptureTextHandoff.shared()
        let availability = UserDefaultsCaptureCloudAvailability.shared()
        let client = CaptureCloudTextClient(store: store,
            mayUseCloud: { CaptureCloudAvailability.shouldHandoff(availability?.state()) },
            wake: { try await mado.deliverTextRequest() },
            postRequest: { post(CaptureBarIdentity.textRequestNotification) },
            postWithdraw: { post(CaptureBarIdentity.textWithdrawNotification) },
            now: Date.init, continuousTime: CaptureContinuousClock.seconds,
            poll: { try? await Task.sleep(for: .milliseconds(25)) })
        return CaptureTextSender(client: client, onDevice: CaptureRecogniseTextPresenter.onDevice)
    }

    private static func post(_ name: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString), nil, nil, true)
    }

    func recognise(_ png: Data, selectedAt: TimeInterval,
                   frontApp: CaptureTableRequest.FrontApp? = nil,
                   observeAsking: @escaping @Sendable (Bool) async -> Void = { _ in }) async throws -> TextRecognitionResult {
        let attempt = await client.recognise(png, selectedAt: selectedAt, frontApp: frontApp,
                                             observeAsking: observeAsking)
        // A dead or withdrawn consent lease can end inside the asking branch. Resume the helper's timer before
        // on-device fallback, even when the client had no explicit resumed state to report.
        await observeAsking(false)
        try Task.checkCancellation()
        switch attempt {
        case .cloud(let text):
            Self.logger.notice("capture text engine=cloud")
            return TextRecognitionResult(text: text, characterCount: text.count, engine: .cloud, isEmpty: text.isEmpty)
        case .onDevice(let reason):
            if let reason { Self.logger.notice("capture text engine=onDevice fallback=\(Self.name(reason), privacy: .public)") }
            else { Self.logger.notice("capture text engine=onDevice") }
            let result = try await onDevice(png)
            return TextRecognitionResult(text: result.text, characterCount: result.characterCount,
                                         engine: .onDevice, isEmpty: result.isEmpty, fallbackReason: reason,
                                         lines: result.lines)
        }
    }

    private static func name(_ value: CloudFallbackReason) -> String {
        switch value { case .quota: "quota"; case .auth: "auth"; case .offline: "offline"; case .timeout: "timeout"; case .failure: "failure" }
    }

    static func clearOnHelperLaunch() {
        FileCaptureTextHandoff.shared()?.clearOnHelperLaunch()
        FileCaptureBackgroundLaunchMark.shared(container: FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: CaptureBarIdentity.appGroupID))?.clear()
    }
}
