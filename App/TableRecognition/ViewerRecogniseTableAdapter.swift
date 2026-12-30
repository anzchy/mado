import AppKit
import MadoApplication
import MadoCore
import MadoInfrastructure
import MadoMacUI

/// View › 识别表格… on the viewer's image (#874): the consent sheet naming the real host, the working sheet with
/// Cancel, and the result panel. One adapter per viewer window; the flow model owns the rules.
///
/// Setup needed and Cloud Recognition off show the first-use dialogs of state 41 (`setup`, `off`; #877): Set Up or
/// Open Settings opens Settings at its group while the image waits, and the dialog then offers Continue Recognition.
/// Classified failures show state 41's next steps (#876), with a neutral Cancel exit; local Text Only starts only
/// when its own button is clicked.
///
/// 截图并识别表格 (#878) runs the same flow on a captured region with no viewer: its sheets go on `captureHost`, a
/// transparent window shown only while a sheet is up, and Select Again and Recognise Text Only go back to the helper.
@MainActor final class ViewerRecogniseTableAdapter {
    typealias FlowFactory = @MainActor (any TableClipboardWriting, @escaping @MainActor () -> Void) -> RecogniseTableFlow
    weak var controller: CanvasWindowController?
    var pasteboard: NSPasteboard = .general
    /// The App's settings, keychain, transport and consent store; tests inject fakes.
    var makeFlow: FlowFactory = { clipboard, onChange in
        RecogniseTableFlow(settings: CloudRecognitionAppServices.tableConfiguration,
                           credentials: CloudRecognitionAppServices.tableKeys,
                           transport: CloudRecognitionAppServices.tableTransport, clipboard: clipboard,
                           recordConsent: { host in
                               await CloudRecognitionAppServices.tablePreferences.setConsent(true, forHost: host)
                           }, onChange: onChange)
    }
    var presentConsent: @MainActor (NSWindow?, NSAlert, @escaping @MainActor (Bool) -> Void) -> Void = { window, alert, answer in
        guard let window else { answer(alert.runModal() == .alertFirstButtonReturn); return }
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { answer(response == .alertFirstButtonReturn) }
        }
    }
    /// Shows the working sheet; `onCancel` runs only when the user clicks Cancel, not when the sheet is ended.
    var presentWorking: @MainActor (NSWindow?, NSAlert, @escaping @MainActor () -> Void) -> Void = { window, alert, onCancel in
        guard let window else { return }
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { MainActor.assumeIsolated { onCancel() } }
        }
    }
    var dismissWorking: @MainActor (NSWindow?, NSAlert) -> Void = { window, alert in
        guard let window, alert.window.sheetParent === window else { return }
        window.endSheet(alert.window, returnCode: .abort)
    }
    /// Ends the consent sheet when the run it asks for is abandoned (the viewer moved to another image).
    var dismissConsent: @MainActor (NSWindow?, NSAlert) -> Void = { window, alert in
        guard let window, alert.window.sheetParent === window else { return }
        window.endSheet(alert.window, returnCode: .abort)
    }
    /// Shows a first-use dialog (state 41 `setup`, `off`, or the same dialog waiting with Continue Recognition);
    /// `answer` is true for its first button (Set Up, Open Settings, Continue Recognition), false for Cancel (#877).
    var presentGuide: @MainActor (NSWindow?, NSAlert, @escaping @MainActor (Bool) -> Void) -> Void = { window, alert, answer in
        guard let window else { answer(alert.runModal() == .alertFirstButtonReturn); return }
        alert.beginSheetModal(for: window) { response in
            // An ended sheet (.abort) is not an answer: its run is already over.
            guard response != .abort else { return }
            MainActor.assumeIsolated { answer(response == .alertFirstButtonReturn) }
        }
    }
    /// Ends a first-use dialog whose run is abandoned (the viewer moved to another image, the window closed).
    var dismissGuide: @MainActor (NSWindow?, NSAlert) -> Void = { window, alert in
        guard let window, alert.window.sheetParent === window else { return }
        window.endSheet(alert.window, returnCode: .abort)
    }
    /// Set Up opens Settings › 截图 › 表格识别; Open Settings opens the 云识别 group (#877).
    var openSettings: @MainActor (TableRecognitionSetupStep) -> Void = { step in
        (NSApp.delegate as? AppDelegate)?.showSettings(revealing: settingsGroup(for: step))
    }

    /// The Screenshots group each first-use dialog's Set Up or Open Settings opens.
    static func settingsGroup(for step: TableRecognitionSetupStep) -> SettingsCaptureGroup {
        switch step {
        case .connectService: .tableRecognition
        case .turnOnCloudRecognition: .cloudRecognition
        }
    }
    var presentFailure: @MainActor (NSWindow?, NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = { window, alert, answer in
        guard let window else { answer(alert.runModal()); return }
        alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response) } }
    }
    private(set) var flow: RecogniseTableFlow?
    private(set) var panel: RecognisedTablePanel?
    /// The task the run is on now (the checks, then the request after the consent answer); tests await it.
    private(set) var runTask: Task<Void, Never>?
    private var workingAlert: NSAlert?
    private var consentSheet: NSAlert?
    /// The first-use dialog on screen and the state it was drawn for.
    private var guideSheet: (alert: NSAlert, state: RecogniseTableState)?
    private var sourceImage: CGImage?
    private var retryImage: (@Sendable () async throws -> Data)?
    private var retryValidation: @Sendable () async -> Bool = { false }
    private var runInput: ViewerRecognitionInput?
    /// Shared production renderer/encoder; tests hold these ports to prove stale edits never cross the transport.
    var renderEditedImage: @Sendable (CGImage, EditRecipe) async throws -> CGImage =
        ViewerRecogniseTextAdapter.renderedSource
    var encodeEditedImage: @Sendable (CGImage) async throws -> Data = ViewerRecogniseTextAdapter.sourceData
    /// Capture selection is supplied by the capture entry path (#878/#879).
    var selectAgain: (@MainActor () -> Void)?
    var recogniseTextOnly: @MainActor (CanvasWindowController) -> Void = { $0.recogniseTextAdapter.startOnDevice() }
    var recognisePreparedTextOnly: @MainActor (CanvasWindowController, CGImage) -> Void = {
        $0.recogniseTextAdapter.startOnDevice(preparedImage: $1)
    }
    /// The capture path's Recognise Text Only: the helper recognises the same region on this Mac (#878).
    var recogniseCapturedTextOnly: (@MainActor (UUID) -> Void)?
    /// Clears an accepted, unrequested claim when its capture flow closes or is cancelled.
    var captureRunEnded: (@MainActor (UUID) -> Void)?
    /// The accepted request that produced this capture flow. A later run replaces it, but old callbacks retain
    /// their flow/panel guards and cannot act on the replacement (#962).
    private var capturedNonce: UUID?
    /// The capture path's window for the sheets (#878); nil for a viewer's adapter.
    let captureHost: NSWindow?
    /// Puts the capture host in front and key, so its sheet takes the keyboard (#878). Mado's activation is asked for
    /// only when no other app is in front (#973 fix2 r1): the host is a non-activating panel and its sheet took Space
    /// and Esc with Warp active (device a1-w-warp-space), while a request honoured late left Mado in front after the
    /// give-back.
    static func showCaptureHost(_ host: NSWindow) {
        host.center()
        host.makeKeyAndOrderFront(nil)
        let activates = hostActivatesMado(frontmost: FrontApps.frontmost().map(FrontApps.role))
        FrontApps.logLine("capture host shown activates=\(activates)")
        // The host is held as Mado's own dialog before it is shown (#1273 fix1), which covers this activation.
        if activates { NSApp.activate() }
    }
    var showHost: @MainActor (NSWindow) -> Void = ViewerRecogniseTableAdapter.showCaptureHost
    /// Brings Mado forward when the capture path's result panel appears (#967 fix1), so the panel is in front and
    /// takes the keyboard. The helper no longer activates a running Mado, and the cooperative `activate()` is
    /// declined while another app is frontmost (device c2), so this one asks outright; a cancelled dialog, a declined
    /// consent or a dismissed failure never comes here. Tests record it.
    var activateForResult: @MainActor () -> Void = { NSApp.activate(ignoringOtherApps: true) }
    /// Where this adapter notes Mado's own activations (#1273 fix1); tests inject their own.
    var ownActivation = CaptureOwnActivation.shared
    /// Whether Mado is active now: no activation follows a request then, so none is noted (#1273 fix1).
    var isMadoActive: @MainActor () -> Bool = { NSApp.isActive }
    /// Reports each time Mado itself becomes active; returns how to stop (#973 fix2 r1). Tests drive it.
    var madoActivations: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void = FrontApps.madoActivations
    /// Runs `body` on the main actor after `delay` seconds (#973 fix2 r1). Tests drive it.
    var afterDelay: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { body() } }
    }
    /// One public line per host moment (#973 fix2 r1): roles, paths and Booleans only. Tests record it.
    var frontLog: @MainActor (String) -> Void = FrontApps.logLine
    /// How long after a give-back Mado's own activation is taken back (#973 fix2 r1).
    static let giveBackAgainWindow: TimeInterval = 1

    /// Whether the host asks for Mado's activation as it comes up (#973 fix2 r1), given the role of the app in front.
    static func hostActivatesMado(frontmost: FrontAppRole?) -> Bool {
        guard let frontmost else { return true }
        return frontmost == FrontAppRole.mado
    }
    /// Notes the app in front as the capture host comes up and returns how to give it the front back; nil when Mado
    /// is in front (#973). The host panel is non-activating, but a sheet on it is the alert's own panel, which does
    /// not prevent activation: a mouse click on its buttons activates Mado and raises the viewer, while Esc and Space
    /// do not. Every exit that shows no result and opens no Settings gives the front back (a no-op when that app is
    /// still in front). Tests record it.
    /// The capture helper is never the noted app: with it in front, the app the user left for it is (#973 fix2).
    /// The app a table request names is the one to give back when the helper is in front (#973 fix2 r1).
    var rememberFrontmostApp: @MainActor (CaptureTableRequest.FrontApp?) -> (@MainActor () -> Void)? =
        ViewerRecogniseTableAdapter.remembering(FrontApps.note, frontmost: { FrontApps.frontmost() },
                                                resolve: FrontApps.resolve, give: { FrontApps.give($0) })
    /// While the capture host is up, reports each other app that becomes active, as how to give it the front back;
    /// returns how to stop (#973 fix1). The host floats over every app, so the user can move to another one before
    /// answering its dialog; the front then goes back to the app the user left last. The capture helper's activation
    /// is not such a move (#973 fix2). Tests drive it.
    var watchFrontmostApps: @MainActor (@escaping @MainActor (@escaping @MainActor () -> Void) -> Void)
        -> @MainActor () -> Void = ViewerRecogniseTableAdapter.watching(FrontApps.note,
            subscribe: FrontApps.workspaceActivations, give: { FrontApps.give($0) })
    /// The capture host is up (shown by `presentCaptureHost`) and how to give the front back when it goes (#973).
    private var captureHostUp = false
    /// The app the table request being run names (#973 fix2 r1), set by the receiver; nil when it names none.
    var handedOffFront: CaptureTableRequest.FrontApp?
    private var giveFrontBack: (@MainActor () -> Void)?
    /// The running watch of other apps (#973 fix1): its identity, so a late report from an ended one is ignored.
    private var frontWatch: (id: UUID, stop: @MainActor () -> Void)?
    /// After a give-back, the watch for Mado's own activation within `giveBackAgainWindow` (#973 fix2 r1).
    private var giveAgainWatch: (id: UUID, stop: @MainActor () -> Void)?

    /// How to give the front back to `app`, judged when it is given (#973 fix1).
    static func giveFront(to app: NSRunningApplication) -> @MainActor () -> Void {
        {
            let accepted = restoreFront(isTerminated: app.isTerminated, isHidden: app.isHidden) {
                app.activate(options: [])
            }
            FrontApps.logLine("capture host give-back accepted=\(accepted)")
        }
    }

    /// Gives the front back to an app in the state it is in now; returns whether it took the front (#973 fix1). An
    /// app that quit while the dialog was up is not asked, and one the user hid is not revived. Activation can be
    /// refused (an app that cannot be activated); Mado then stays in front, as before #973, with no second try.
    static func restoreFront(isTerminated: Bool, isHidden: Bool, activate: () -> Bool) -> Bool {
        guard !isTerminated, !isHidden else { return false }
        return activate()
    }
    /// The image the run started on (#874 fix1 WI-1): the loader generation and the shown item and revision.
    private var runGeneration: UUID?
    private var runKey: RenderKey?
    nonisolated(unsafe) private var closeObserver: (any NSObjectProtocol)?

    init(controller: CanvasWindowController) {
        self.controller = controller
        captureHost = nil
        if let window = controller.window {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowClosed() }
            }
        }
        observeImageGeneration()
    }
    deinit { if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) } }

    /// 截图并识别表格 (#878): no viewer; the sheets go on `captureHost`.
    init(captureHost: NSWindow) {
        self.captureHost = captureHost
    }

    /// The window the sheets go on.
    private var window: NSWindow? { captureHost ?? controller?.window }

    /// Recognises a captured region (#878): the PNG the helper read, as it is; Retry sends the same bytes. Ignored
    /// while a run is busy.
    func startCaptured(png: Data, nonce: UUID) {
        guard captureHost != nil, flow?.isBusy != true else { return }
        endCapturedRun()
        closePanel(returnFocus: false)
        // Closing an older failed flow renders `.idle` synchronously. Finish that teardown before assigning the
        // replacement's nonce, or its idle render would clear the new claim through captureRunEnded.
        flow?.close()
        consentSheet = nil
        capturedNonce = nonce
        sourceImage = CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let source: @Sendable () async throws -> Data = { png }
        retryImage = source
        retryValidation = { true }
        let flow = makeFlow(NativeTablePasteboard(pasteboard)) { [weak self] in self?.render() }
        self.flow = flow
        runTask = flow.start(image: source)
    }

    /// The capture host shows only while one of the flow's sheets needs it (#878). A result keeps Mado in front;
    /// any other end gives the front back (#973). Retry restarts the run through `.idle` with its checks running
    /// (`busy`): that is not an end, so the host stays up with its note (#973 fix1).
    private func showCaptureHost(for state: RecogniseTableState, busy: Bool) {
        switch state {
        case .setupNeeded, .cloudOff, .awaitingSetup, .consent, .preparing, .working, .notSent, .failed:
            presentCaptureHost()
        case .idle where busy:
            break
        case .idle, .cancelled:
            dismissCaptureHost(givingFrontBack: true)
        case .result:
            dismissCaptureHost(givingFrontBack: false)
        }
    }

    /// Shows the capture host, first noting the app in front (#973).
    func presentCaptureHost() {
        guard let captureHost, !captureHostUp else { return }
        FrontApps.cancelPendingGiveBack()
        stopGiveAgainWatch()
        captureHostUp = true
        giveFrontBack = rememberFrontmostApp(handedOffFront)
        let id = UUID()
        let stop = watchFrontmostApps { [weak self] back in
            guard let self, self.frontWatch?.id == id else { return }
            self.giveFrontBack = back
        }
        frontWatch = (id, stop)
        ownActivation.dialogShown(self)
        showHost(captureHost)
    }

    private func stopFrontWatch() {
        let watch = frontWatch
        frontWatch = nil
        watch?.stop()
    }

    /// Hides the capture host; unless Mado is to stay in front, the app noted when it came up gets the front back.
    func dismissCaptureHost(givingFrontBack: Bool) {
        captureHost?.orderOut(nil)
        ownActivation.dialogGone(self)
        guard captureHostUp else { return }
        let back = giveFrontBack
        captureHostUp = false
        giveFrontBack = nil
        handedOffFront = nil
        stopFrontWatch()
        frontLog("capture host down path=\(givingFrontBack ? "noResult" : "result") noted=\(back != nil)")
        guard givingFrontBack, let back else { return }
        back()
        giveBackAgainIfMadoActivates(back)
    }

    /// Mado becoming active just after a give-back (a late activation request, or AppKit raising the viewer after the
    /// host went) is not the user's choice: the front goes back once more. Later, it is (#973 fix2 r1).
    private func giveBackAgainIfMadoActivates(_ back: @escaping @MainActor () -> Void) {
        stopGiveAgainWatch()
        let id = UUID()
        let stop = madoActivations { [weak self] in
            guard let self, self.giveAgainWatch?.id == id else { return }
            self.stopGiveAgainWatch()
            self.frontLog("capture host give-back again reason=madoActivated")
            back()
        }
        giveAgainWatch = (id, stop)
        FrontApps.replacePendingGiveBack(id: id) { [weak self] in self?.stopGiveAgainWatch() }
        afterDelay(Self.giveBackAgainWindow) { [weak self] in
            guard let self, self.giveAgainWatch?.id == id else { return }
            self.stopGiveAgainWatch()
        }
    }

    private func stopGiveAgainWatch() {
        let watch = giveAgainWatch
        giveAgainWatch = nil
        if let watch { FrontApps.clearPendingGiveBack(id: watch.id) }
        watch?.stop()
    }

    /// Set Up or Open Settings from a dialog of this run (#877). On the capture path, Settings' activation is Mado's
    /// own (#1273 fix1): it is noted first, as the host may be gone when it arrives.
    func openSettingsForRun(_ step: TableRecognitionSetupStep) {
        if captureHost != nil { ownActivation.note(isActive: isMadoActive()) }
        openSettings(step)
    }

    /// Settings is opened on purpose (Set Up, Open Settings): the host's end then stays in Mado (#973), even if the
    /// user visits another app before Continue Recognition or Cancel, so the watch stops too (#973 fix1).
    func keepMadoInFront() {
        frontLog("capture host keep path=settings")
        giveFrontBack = nil
        stopFrontWatch()
    }

    /// An image is shown, not in Annotate, and no run is waiting for consent or the service.
    var canStart: Bool {
        guard let controller, controller.window != nil, !controller.session.isAnnotating,
              !controller.canvas.isHidden, controller.canvas.currentRecognitionInput != nil else { return false }
        return flow?.isBusy != true
    }

    func start() {
        guard canStart, let controller, let input = controller.canvas.currentRecognitionInput else { return }
        closePanel(returnFocus: false)
        let imageLoader = controller.session.imageLoader
        sourceImage = input.image
        runInput = input
        runGeneration = imageLoader.generation
        runKey = imageLoader.presented?.key
        // Identity keeps #874's original-byte/PNG policy. An accepted edit always uses a fresh full-source decode,
        // the captured recipe rendered once, and a pixel-only PNG. Neither path sends file metadata or a preview.
        let current: @Sendable () async -> Bool = { [weak self] in
            await self?.isCurrent == true
        }
        let renderEditedImage = self.renderEditedImage
        let encodeEditedImage = self.encodeEditedImage
        let source: @Sendable () async throws -> Data = { [weak self] in
            guard await current() else { throw CancellationError() }
            if input.recipe.isIdentity {
                if let original = await imageLoader.recognitionOriginal(
                        maximumByteCount: TableRecognitionSource.maximumOriginalBytes),
                   let payload = TableRecognitionSource.payload(from: original) {
                    guard await current() else { throw CancellationError() }
                    let full = CGImageSourceCreateWithData(payload as CFData, nil)
                        .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                    await MainActor.run { if self?.isCurrent == true { self?.sourceImage = full ?? input.image } }
                    return payload
                }
                let reduced = input.decodedPixelSize != input.sourcePixelSize
                let full: CGImage?
                if reduced {
                    guard let decoded = try await imageLoader.recognitionImage(maximumPixelSize:
                            max(Int(input.sourcePixelSize.width), Int(input.sourcePixelSize.height))) else {
                        throw TableRecognitionBlock.unsupportedImage
                    }
                    full = decoded
                } else {
                    full = nil
                }
                guard await current() else { throw CancellationError() }
                let pixels = full ?? input.image
                let data = try await ViewerRecogniseTextAdapter.sourceData(image: pixels)
                guard await current() else { throw CancellationError() }
                await MainActor.run { if self?.isCurrent == true { self?.sourceImage = pixels } }
                return data
            }
            let full = input.sourcePixelSize
            guard let decoded = try await imageLoader.recognitionImage(maximumPixelSize:
                    max(Int(full.width), Int(full.height))),
                  decoded.width == Int(full.width), decoded.height == Int(full.height) else {
                throw TableRecognitionBlock.unsupportedImage
            }
            guard await current() else { throw CancellationError() }
            let pixels: CGImage
            do { pixels = try await renderEditedImage(decoded, input.recipe) }
            catch is CancellationError { throw CancellationError() }
            catch { throw TableRecognitionBlock.unsupportedImage }
            guard await current() else { throw CancellationError() }
            let data = try await encodeEditedImage(pixels)
            guard await current() else { throw CancellationError() }
            await MainActor.run { if self?.isCurrent == true { self?.sourceImage = pixels } }
            return data
        }
        retryImage = source
        retryValidation = current
        flow?.close()
        consentSheet = nil
        let flow = makeFlow(NativeTablePasteboard(pasteboard)) { [weak self] in self?.render() }
        self.flow = flow
        runTask = flow.start(image: source, isCurrent: current)
    }

    private func render() {
        guard let flow else { return }
        // Every change of a run checks at once that the viewer still shows the run's image (#874 fix2 WI-2): a
        // change queued before a move to another image (the transport's start, the answer) ends the run instead of
        // showing anything for it. The generation observer alone runs later, after such a change. A result already
        // in its panel stays with its own image, and Copy Table keeps working there (WI-4).
        if panel == nil, flow.state != .idle, !isCurrent {
            flow.close()
            return
        }
        if !Self.showsWorkingSheet(flow.state), let alert = workingAlert {
            workingAlert = nil
            dismissWorking(window, alert)
        }
        if case .consent = flow.state {} else if let alert = consentSheet {
            consentSheet = nil
            dismissConsent(window, alert)
        }
        if let guide = guideSheet, guide.state != flow.state {
            guideSheet = nil
            dismissGuide(window, guide.alert)
        }
        showCaptureHost(for: flow.state, busy: flow.isBusy)
        switch flow.state {
        case .idle, .cancelled:
            if !flow.isBusy { endCapturedRun() }
        case .consent(let host):
            guard consentSheet == nil else { return }
            let alert = Self.consentAlert(host: host)
            consentSheet = alert
            presentConsent(window, alert) { [weak self, weak flow] granted in
                guard let self, let flow, self.flow === flow else { return }
                if self.consentSheet === alert { self.consentSheet = nil }
                if let task = flow.answerConsent(granted) { self.runTask = task }
            }
        case .preparing, .working:
            // One sheet for the whole run. It says the image was sent only after request-body progress (#937);
            // until then it shows the title, the bar and Cancel.
            let alert: NSAlert
            if let workingAlert { alert = workingAlert } else {
                alert = Self.workingAlert()
                workingAlert = alert
                presentWorking(window, alert) { [weak self, weak flow] in
                    guard let self, let flow, self.flow === flow else { return }
                    flow.cancel()
                }
            }
            if case .working(let host) = flow.state { Self.sentLine(of: alert)?.stringValue = Self.sentText(host: host) }
        case .result(let result):
            // A result for an image the viewer has left was dropped above; one already in its panel stays there.
            showPanel(result)
        case .setupNeeded, .cloudOff, .awaitingSetup:
            showGuide(for: flow, in: window)
        case .notSent, .failed:
            guard let alert = Self.noticeAlert(for: flow.state) else { return }
            if selectAgain == nil,
               let button = alert.buttons.first(where: { $0.title == String(localized: "Select Again") }) {
                button.title = String(localized: "Select Again (Coming Soon)")
                button.setAccessibilityLabel(String(localized: "Select Again, Coming Soon"))
                button.keyEquivalent = ""
                button.isEnabled = false
            }
            let state = flow.state
            presentFailure(window, alert) { [weak self, weak flow] response in
                guard let self, let flow, self.flow === flow, flow.state == state else { return }
                self.handleFailure(response, for: state)
                // The capture path has nothing behind the sheet: an answer that starts no new run ends this one.
                if self.captureHost != nil, flow.state == state { flow.close() }
            }
        }
    }

    /// State 41 `setup` or `off`; once Set Up or Open Settings was clicked, the same dialog with Continue Recognition.
    private func showGuide(for flow: RecogniseTableFlow, in window: NSWindow?) {
        let state = flow.state
        guard guideSheet?.state != state else { return }
        let step: TableRecognitionSetupStep, waiting: Bool
        switch state {
        case .setupNeeded: (step, waiting) = (.connectService, false)
        case .cloudOff: (step, waiting) = (.turnOnCloudRecognition, false)
        case .awaitingSetup(let awaited): (step, waiting) = (awaited, true)
        default: return
        }
        let alert = Self.setupAlert(step, waiting: waiting)
        guideSheet = (alert, state)
        presentGuide(window, alert) { [weak self, weak flow] first in
            guard let self, let flow, self.flow === flow, self.guideSheet?.alert === alert else { return }
            // The click ended the sheet: forget it before the flow moves on and draws the next one.
            self.guideSheet = nil
            guard first else { flow.cancel(); return }
            if waiting {
                if let task = flow.continueRecognition() { self.runTask = task }
            } else if let opened = flow.beginSetup() {
                self.keepMadoInFront()
                self.openSettingsForRun(opened)
            }
        }
    }

    private func showPanel(_ result: RecognisedTableResult) {
        guard let flow else { return }
        if let panel { panel.update(result); return }
        let panel = RecognisedTablePanel(result: result, sourceImage: sourceImage)
        panel.onCopy = { [weak self] in self?.flow?.copyTable() }
        panel.onClose = { [weak self] in self?.closePanel(returnFocus: true) }
        panel.onEditCell = { [weak self] row, column, text in self?.flow?.editCell(row: row, column: column, to: text) }
        panel.onUndo = { [weak self] in self?.flow?.undoEdit() }
        panel.onCopyMarkdown = { [weak self] in self?.flow?.copyMarkdown() }
        panel.onCopyForSpreadsheet = { [weak self] in self?.flow?.copyForSpreadsheet() }
        panel.markdownForEditing = { [weak self] in self?.flow?.markdownForEditing }
        panel.onReplaceMarkdown = { [weak self] text in self?.flow?.replaceCells(fromMarkdown: text) ?? .notTheSameShape }
        panel.canRecogniseTextOnly = { [weak self] in
            guard let self else { return false }
            if self.captureHost != nil { return self.recogniseCapturedTextOnly != nil }
            guard let controller = self.controller else { return false }
            return self.isCurrent && controller.recogniseTextAdapter.canStart
        }
        panel.onRecogniseTextOnly = { [weak self, weak panel, weak flow] in
            guard let self, let panel, let flow, self.panel === panel, self.flow === flow else { return }
            self.recogniseTextOnlyFromPanel()
        }
        self.panel = panel
        if captureHost == nil, let frame = controller?.window?.frame {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        } else {
            panel.center()
        }
        if captureHost != nil {
            // The result panel is Mado's own window, and so is the activation that brings it forward (#1273 fix1).
            ownActivation.dialogShown(panel)
            ownActivation.note(isActive: isMadoActive())
            activateForResult()
        }
        panel.makeKeyAndOrderFront(nil)
        _ = panel.makeFirstResponder(panel.copyButton)
    }

    /// More › Recognise Text Only (On-device), only on its own click: the table panel gives way to the viewer's
    /// on-device text recognition of the same image. Nothing is sent.
    private func recogniseTextOnlyFromPanel() {
        if captureHost != nil, let recogniseCapturedTextOnly, let nonce = capturedNonce {
            closePanel(returnFocus: false, preservingTextOnlyClaim: true)
            recogniseCapturedTextOnly(nonce)
            return
        }
        guard let controller, isCurrent, controller.recogniseTextAdapter.canStart else { return }
        let prepared = runInput?.recipe.isIdentity == false ? sourceImage : nil
        closePanel(returnFocus: true)
        if let prepared { recognisePreparedTextOnly(controller, prepared) }
        else { recogniseTextOnly(controller) }
    }

    /// Closing the panel ends the run; focus goes back to the image (story 52).
    private func closePanel(returnFocus: Bool, preservingTextOnlyClaim: Bool = false) {
        if preservingTextOnlyClaim { capturedNonce = nil } else { endCapturedRun() }
        guard let panel else { return }
        ownActivation.dialogGone(panel)
        self.panel = nil
        sourceImage = nil
        retryImage = nil
        panel.onCopy = {}
        panel.onClose = {}
        panel.onEditCell = { _, _, _ in }
        panel.onUndo = {}
        panel.onRecogniseTextOnly = {}
        panel.orderOut(nil)
        panel.close()
        flow?.close()
        guard returnFocus, let controller, let window = controller.window else { return }
        window.makeKeyAndOrderFront(nil)
        controller.session.updateFocus(.canvas)
        _ = window.makeFirstResponder(controller.canvas)
    }

    private func windowClosed() {
        flow?.close()
        if let alert = workingAlert { workingAlert = nil; dismissWorking(controller?.window, alert) }
        consentSheet = nil
        guideSheet = nil
        closePanel(returnFocus: false)
        flow = nil
        sourceImage = nil
        retryImage = nil
        endCapturedRun()
    }

    private func endCapturedRun() {
        guard let nonce = capturedNonce else { return }
        capturedNonce = nil
        captureRunEnded?(nonce)
    }

    /// The viewer still shows the image the run started on.
    private var isCurrent: Bool {
        if captureHost != nil { return true }
        guard let controller, let runInput, controller.canvas.recognitionInputIsCurrent(runInput) else { return false }
        let loader = controller.session.imageLoader
        guard loader.generation == runGeneration else { return false }
        let key = loader.presented?.key
        return key?.itemID == runKey?.itemID && key?.revision == runKey?.revision
    }

    /// Moving to another image while a run waits for consent, prepares or sends ends that run: its sheets go and
    /// its answer is dropped (#874 fix1 WI-1). A result already in the panel stays with its own image.
    private func observeImageGeneration() {
        guard let controller else { return }
        withObservationTracking {
            _ = controller.session.imageLoader.generation
            _ = controller.session.editRecipe
            _ = controller.session.recognitionInputEpoch
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let flow = self.flow, flow.isBusy, !self.isCurrent { flow.close() }
                self.observeImageGeneration()
            }
        }
    }

    // MARK: - Sheets (state 41 `consent`, `working`)

    /// State 41 `consent`. Wording marked owner confirm in the grilling record (decision 3), shipped as written.
    static func consentAlert(host: String) -> NSAlert {
        let alert = NSAlert()
        alert.window.identifier = CaptureConsentNotice.recognitionSheetIdentifier
        alert.alertStyle = .informational
        alert.messageText = String(format: String(localized: "Send this image to %@ to recognise the table?"), host)
        alert.informativeText = String(localized: "The image leaves your Mac, is processed by that service, and its privacy policy applies. You can turn off Cloud Recognition in Settings at any time.")
            + "\n\n" + String(localized: "Consent covers only this server; a different address asks again.")
        alert.addButton(withTitle: String(localized: "Agree and Recognise"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert
    }

    /// State 41 `setup` (connectService) or `off` (turnOnCloudRecognition), in the words of the state page. While
    /// the run waits for setup (`waiting`), the same dialog offers Continue Recognition in place of Set Up or Open
    /// Settings. `localize` turns a catalogue key into the shown text; tests pass a language's catalogue.
    static func setupAlert(_ step: TableRecognitionSetupStep, waiting: Bool,
                           localize: (String) -> String = { String(localized: String.LocalizationValue($0)) }) -> NSAlert {
        let alert = NSAlert()
        alert.window.identifier = CaptureConsentNotice.recognitionSheetIdentifier
        switch step {
        case .connectService:
            alert.alertStyle = .informational
            alert.messageText = localize("Connect a recognition service first")
            alert.informativeText = localize("You can continue once setup is done. No image has been sent yet.")
                + "\n\n" + localize("Settings needs an access key for a recognition service. If you don't have one, Settings shows how to get it.")
            alert.addButton(withTitle: localize(waiting ? "Continue Recognition" : "Set Up"))
        case .turnOnCloudRecognition:
            alert.alertStyle = .warning
            alert.messageText = localize("Cloud Recognition is off")
            alert.informativeText = localize("Turn on Allow Cloud Recognition in Settings to recognise tables. No image has been sent.")
            alert.addButton(withTitle: localize(waiting ? "Continue Recognition" : "Open Settings"))
        }
        alert.addButton(withTitle: localize("Cancel"))
        return alert
    }

    static func showsWorkingSheet(_ state: RecogniseTableState) -> Bool {
        switch state {
        case .preparing, .working: true
        default: false
        }
    }

    static let sentLineIdentifier = NSUserInterfaceItemIdentifier("table.working.sent")

    /// State 41 `working`'s sentence, shown only once the request is with the service.
    static func sentText(host: String) -> String {
        sentText(host: host, format: String(localized: "The image was sent to %@. This usually takes a few seconds to over ten seconds."))
    }

    /// `sentText(host:)` with the sentence `format` of a given language. A host longer than `sentHostLimit`
    /// characters keeps its start and its end with "…" between them, so the sentence fits the line (#874 fix2 WI-5).
    static func sentText(host: String, format: String) -> String { String(format: format, shownHost(host)) }

    static let sentHostLimit = 40

    static func shownHost(_ host: String) -> String {
        guard host.count > sentHostLimit else { return host }
        let head = (sentHostLimit - 1) / 2
        return host.prefix(head) + "…" + host.suffix(sentHostLimit - 1 - head)
    }

    /// The working sheet's "was sent" line: empty until the service calls the transport.
    static func sentLine(of alert: NSAlert) -> NSTextField? {
        alert.accessoryView?.subviews.first { $0.identifier == sentLineIdentifier } as? NSTextField
    }

    /// State 41 `working`: the title, the line that names the host once the image was sent (empty before), an
    /// indeterminate bar, and Cancel. The line has its room from the start, so the sheet does not change size.
    static func workingAlert() -> NSAlert {
        let alert = NSAlert()
        alert.window.identifier = CaptureConsentNotice.recognitionSheetIdentifier
        alert.alertStyle = .informational
        alert.messageText = String(localized: "Recognising table…")
        alert.informativeText = ""
        let sent = NSTextField(wrappingLabelWithString: "")
        sent.identifier = sentLineIdentifier
        sent.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        sent.frame = NSRect(x: 0, y: 48, width: 260, height: 42)
        let progress = NSProgressIndicator(frame: NSRect(x: 0, y: 30, width: 260, height: 12))
        progress.style = .bar
        progress.isIndeterminate = true
        progress.startAnimation(nil)
        let fine = NSTextField(wrappingLabelWithString: String(localized: "Cancelling doesn't retry automatically; a request already sent may have been charged."))
        fine.font = NSFont.systemFont(ofSize: 11)
        fine.textColor = .secondaryLabelColor
        fine.frame = NSRect(x: 0, y: 0, width: 260, height: 26)
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 90))
        accessory.addSubview(sent)
        accessory.addSubview(progress)
        accessory.addSubview(fine)
        alert.accessoryView = accessory
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert
    }

    /// State 41 failures. Every action needs a separate click; no failure writes to the clipboard.
    /// Setup and Cloud Recognition off retain their own guide dialogs (#877).
    static func noticeAlert(for state: RecogniseTableState) -> NSAlert? {
        let message: String
        let detail: String
        var actions: [String] = []
        switch state {
        case .notSent(.imageTooLarge):
            message = String(localized: "This image is too large")
            detail = String(localized: "It exceeds the service's size limit and was not sent. Select a smaller area; split a dense or long table into sections.")
                + "\n\n" + String(localized: "The image is never silently reduced: small text may become harder to read.")
            actions = [String(localized: "Select Again"), String(localized: "Recognise Text Only (On-device)")]
        case .failed(.keyRejected):
            message = String(localized: "The service doesn't accept this key")
            detail = String(localized: "Nothing was recognised or copied. Replace the key in Settings.")
                + "\n\n" + String(localized: "Recognise Text Only uses this Mac and returns text, not a table. Click it separately to run.")
            actions = [String(localized: "Open Settings"), String(localized: "Retry"), String(localized: "Recognise Text Only (On-device)")]
        case .failed(.noTable):
            message = String(localized: "No table found")
            detail = String(localized: "The service found no table in this image. Select an area containing just one table.")
                + "\n\n" + String(localized: "Nothing was copied.")
            actions = [String(localized: "Select Again"), String(localized: "Retry"), String(localized: "Recognise Text Only (On-device)")]
        case .failed(.incomplete):
            message = String(localized: "Incomplete result")
            detail = String(localized: "The service's reply was cut off. Rows or columns may be missing, so it was not treated as success. Select a long table in sections.")
                + "\n\n" + String(localized: "The original image and clipboard are unchanged.")
            actions = [String(localized: "Select Again"), String(localized: "Retry"), String(localized: "Recognise Text Only (On-device)")]
        case .failed(.offline):
            message = String(localized: "Can't connect to the internet")
            detail = String(localized: "Check your connection and retry. The image was not sent.")
            actions = [String(localized: "Retry"), String(localized: "Open Settings"), String(localized: "Recognise Text Only (On-device)")]
        case .failed(.offlineAfterStart):
            message = String(localized: "Can't connect to the internet")
            detail = String(localized: "Check your connection and retry. If the connection dropped mid-send, the image may have been partly sent.")
            actions = [String(localized: "Retry"), String(localized: "Open Settings"), String(localized: "Recognise Text Only (On-device)")]
        case .notSent:
            message = String(localized: "Couldn't recognise the table")
            detail = String(localized: "The image was not sent. Nothing was copied.")
        case .failed:
            message = String(localized: "Couldn't recognise the table")
            detail = String(localized: "Nothing was copied. The original image and the clipboard are unchanged.")
        case .idle, .setupNeeded, .cloudOff, .awaitingSetup, .consent, .preparing, .working, .result, .cancelled:
            return nil
        }
        if actions.isEmpty {
            actions = [String(localized: "OK")]
        } else {
            // The native sheet must always have a way out that neither sends nor copies anything.
            actions.append(String(localized: "Cancel"))
        }
        let alert = NSAlert()
        alert.window.identifier = CaptureConsentNotice.recognitionSheetIdentifier
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        for action in actions { alert.addButton(withTitle: action) }
        if actions.last == String(localized: "Cancel") { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        return alert
    }

    private func handleFailure(_ response: NSApplication.ModalResponse, for state: RecogniseTableState) {
        guard isCurrent, let alert = Self.noticeAlert(for: state) else { return }
        let index = Int(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        guard alert.buttons.indices.contains(index) else { return }
        let action = alert.buttons[index].title
        if action == String(localized: "Open Settings") {
            keepMadoInFront()
            openSettingsForRun(.connectService)
        } else if action == String(localized: "Retry"), let retryImage, let flow {
            runTask = flow.start(image: retryImage, isCurrent: retryValidation)
        } else if action == String(localized: "Select Again") {
            selectAgain?()
        } else if action == String(localized: "Recognise Text Only (On-device)") {
            if captureHost != nil, let nonce = capturedNonce { recogniseCapturedTextOnly?(nonce) }
            else if let controller {
                if runInput?.recipe.isIdentity == false, let sourceImage {
                    recognisePreparedTextOnly(controller, sourceImage)
                } else {
                    recogniseTextOnly(controller)
                }
            }
        }
    }
}

extension CanvasWindowController {
    var canRecogniseTableFromMenu: Bool { recogniseTableAdapter.canStart }
    func recogniseTable() { recogniseTableAdapter.start() }
}
