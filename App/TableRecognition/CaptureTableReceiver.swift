import AppKit
import os
import MadoApplication
import MadoInfrastructure

/// The sheets' window for 截图并识别表格 (#878): transparent, so only the sheet shows; it can be key, so the sheet
/// takes the keyboard.
final class CaptureDialogHostWindow: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 420, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
typealias CaptureTableHostWindow = CaptureDialogHostWindow

/// Mado's side of 截图并识别表格 (#878): it takes the helper's request, checks setup before the region selection
/// (T8: state 41 `setup` / `off`, then Continue Recognition), and recognises the captured region through the viewer's
/// flow (T5) on a host window. Select Again and Recognise Text Only go back to the helper.
@MainActor final class CaptureTableReceiver {
    static let shared = CaptureTableReceiver()

    let store: (any CaptureTableHandoffPort)?
    let adapter: ViewerRecogniseTableAdapter
    var now: () -> Date = Date.init
    /// Asked fresh before every selection; tests inject.
    var setupStep: @MainActor () async -> TableRecognitionSetupStep? = {
        await RecogniseTableFlow.setupStep(settings: CloudRecognitionAppServices.tableConfiguration,
                                           credentials: CloudRecognitionAppServices.tableKeys)
    }
    /// One public line per dropped or failed request (#878 fix1 WI-5): kind and reason only.
    var log: @MainActor (String) -> Void = { CaptureTableReceiver.logger.notice("\($0, privacy: .public)") }
    private static let logger = Logger(subsystem: "io.github.anzchy.mado", category: "capture")
    /// Tells the helper (a Darwin notification name).
    var post: @MainActor (String) -> Void = { SettingsPanelWindow.postCaptureSignal($0) }
    /// Held for this receiver's process lifetime: a second Mado copy gets a different owner token (#962).
    var textOnlyClaim = UserDefaultsCaptureTableTextOnlyClaim.shared()
    /// Test observation of accepted nonces; the production write goes through `textOnlyClaim` above.
    var claimTextOnly: @MainActor (UUID) -> Void = { _ in }
    /// The task checking setup now; tests await it.
    private(set) var setupTask: Task<Void, Never>?
    private var setupSheet: NSAlert?

    init(store: (any CaptureTableHandoffPort)? = FileCaptureTableHandoff.shared(),
         host: NSWindow = CaptureDialogHostWindow()) {
        self.store = store
        adapter = ViewerRecogniseTableAdapter(captureHost: host)
        adapter.selectAgain = { [weak self] in self?.post(CaptureBarIdentity.tableSelectNotification) }
        adapter.recogniseCapturedTextOnly = { [weak self] nonce in
            guard let self, self.textOnlyClaim?.requestTextOnly(nonce) == true else { return }
            self.post(UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonce))
        }
        adapter.captureRunEnded = { [weak self] nonce in self?.textOnlyClaim?.clearAccepted(nonce) }
    }

    /// Installed once, at launch: the helper's notification, then a request left before Mado was running.
    private static let bridge: Void = {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { CaptureTableReceiver.shared.receive() } }
        }, CaptureBarIdentity.tableRequestNotification as CFString, nil, .deliverImmediately)
    }()

    static func start() {
        _ = bridge
        shared.receive()
    }

    /// Takes the request, if there is a fresh one, and acts on it.
    func receive() {
        guard let store else {
            log("capture table handoff outcome=failed reason=noContainer")
            return
        }
        var drop: CaptureTableHandoff.Drop?
        let taken = CaptureTableHandoff.take(store, now: now(), dropped: { drop = $0 })
        if let drop { log("capture table handoff outcome=dropped reason=\(drop.rawValue)") }
        guard let taken else { return }
        CaptureConsentNotice.shared.dismissCurrent()
        switch taken.received {
        case .checkSetup: checkSetup(frontApp: taken.frontApp)
        case .recognise(let png, let nonce):
            // A busy run ignores the image (startCaptured); its Recognise Text Only stays with its own request. The
            // drop is logged as the setup path's is (#879 fix1 WI-4): kind and reason only.
            guard adapter.flow?.isBusy != true else {
                log("capture table image outcome=dropped reason=busy")
                return
            }
            textOnlyClaim?.write(nonce)
            claimTextOnly(nonce)
            // The app the capture started over gets the front back if the run ends with no result (#973 fix2 r1).
            adapter.handedOffFront = taken.frontApp
            adapter.startCaptured(png: png, nonce: nonce)
        }
    }

    /// Ready: the helper starts the region selection. Otherwise state 41 `setup` or `off`, before any selection.
    /// A request while a check is still running is used up and dropped (fix1 WI-4), so one press selects once.
    /// `frontApp` is the app the request names (#973 fix2 r1); Continue Recognition's check names none.
    private func checkSetup(frontApp: CaptureTableRequest.FrontApp? = nil) {
        let reason = setupTask != nil ? "checking" : setupSheet != nil ? "dialogShown"
            : adapter.flow?.isBusy == true ? "busy" : nil
        if let reason {
            log("capture table setup outcome=dropped reason=\(reason)")
            return
        }
        adapter.handedOffFront = frontApp
        setupTask = Task { [weak self] in
            guard let self else { return }
            defer { setupTask = nil }
            if let step = await setupStep() { showSetup(step, waiting: false) } else {
                post(CaptureBarIdentity.tableSelectNotification)
            }
        }
    }

    /// Set Up / Open Settings opens Settings and the same dialog waits with Continue Recognition, which checks again.
    private func showSetup(_ step: TableRecognitionSetupStep, waiting: Bool) {
        guard let host = adapter.captureHost else { return }
        let alert = ViewerRecogniseTableAdapter.setupAlert(step, waiting: waiting)
        setupSheet = alert
        // Waiting: Settings has just opened and keeps the keyboard; the dialog waits on the host, as on a viewer.
        if !waiting { adapter.presentCaptureHost() }
        adapter.presentGuide(host, alert) { [weak self] first in
            guard let self, self.setupSheet === alert else { return }
            self.setupSheet = nil
            // Cancel gives the front back to the app the host came up over (#973).
            guard first else { self.adapter.dismissCaptureHost(givingFrontBack: true); return }
            if waiting {
                self.adapter.dismissCaptureHost(givingFrontBack: true)
                self.checkSetup()
            } else {
                self.adapter.keepMadoInFront()
                self.adapter.openSettings(step)
                self.showSetup(step, waiting: true)
            }
        }
    }
}
