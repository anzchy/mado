import AppKit
import MadoApplication

@MainActor final class CaptureConsentNotice {
    static let shared = CaptureConsentNotice()
    static let recognitionSheetIdentifier = NSUserInterfaceItemIdentifier("recognition.dialog.sheet")
    private struct Showing {
        let nonce: UUID
        let host: NSWindow
        let alert: NSAlert
        let monitor: Any?
        let timer: Timer?
        let giveBack: (@MainActor () -> Void)?
        let continuation: CheckedContinuation<CaptureConsentChoice, Never>
    }
    private var showing: Showing?
    var isShowing: Bool { showing != nil }

    static func makeHost() -> NSWindow {
        let host = CaptureDialogHostWindow()
        host.isReleasedWhenClosed = false
        return host
    }

    static func choice(for response: NSApplication.ModalResponse) -> CaptureConsentChoice {
        switch response {
        case .alertFirstButtonReturn: .agree
        case .alertSecondButtonReturn: .decline
        default: .dismiss
        }
    }

    func present(nonce: UUID, handedOffFront: NSRunningApplication? = nil,
                 beat: (@Sendable () -> Void)? = nil) async -> CaptureConsentChoice {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: .dismiss); return }
                if let old = showing { dismiss(nonce: old.nonce) }
                // An app-modal alert prevents a sheet on our host from taking events.
                guard NSApp.modalWindow == nil,
                      !NSApp.windows.contains(where: Self.hasConflictingRecognitionSheet) else {
                    continuation.resume(returning: .dismiss)
                    return
                }
                let front = FrontApps.note.noteAtHostUp(frontmost: FrontApps.frontmost(),
                                                      handedOff: handedOffFront)
                let giveBack = front.map(FrontApps.give)
                let host = Self.makeHost()
                host.title = ""
                host.isReleasedWhenClosed = false
                host.isOpaque = false
                host.backgroundColor = .clear
                host.alphaValue = 0.01
                host.center()
                let alert = Self.alert(localize: { String(localized: String.LocalizationValue($0)) })
                let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let shown = self?.showing,
                          event.window === shown.host || event.window === shown.alert.window else { return event }
                    let escape = event.keyCode == 53
                    let close = event.modifierFlags.contains(.command) &&
                        event.charactersIgnoringModifiers?.lowercased() == "w"
                    if escape || close {
                        self?.dismiss(nonce: nonce)
                        return nil
                    }
                    return event
                }
                NotificationCenter.default.addObserver(self, selector: #selector(sheetWillBegin(_:)),
                    name: NSWindow.willBeginSheetNotification, object: nil)
                let timer = beat.map { beat in
                    Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard self?.showing?.nonce == nonce else { return }
                            beat()
                        }
                    }
                }
                if let timer { RunLoop.main.add(timer, forMode: .common) }
                showing = Showing(nonce: nonce, host: host, alert: alert, monitor: monitor,
                                  timer: timer,
                                  giveBack: giveBack, continuation: continuation)
                ViewerRecogniseTableAdapter.showCaptureHost(host)
                alert.beginSheetModal(for: host) { [weak self] response in
                    self?.finish(nonce: nonce, response: response)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dismiss(nonce: nonce) }
        }
    }

    func dismiss(nonce: UUID) {
        guard let showing, showing.nonce == nonce else { return }
        showing.host.endSheet(showing.alert.window, returnCode: .abort)
        finish(nonce: nonce, response: .abort)
    }

    func dismissCurrent() {
        if let showing { dismiss(nonce: showing.nonce) }
    }

    @objc private func sheetWillBegin(_ notification: Notification) {
        guard let current = showing, let parent = notification.object as? NSWindow,
              parent !== current.host else { return }
        // At willBegin, AppKit has not attached the sheet yet. Inspect it on the next main-queue turn.
        DispatchQueue.main.async { [weak self, weak parent] in
            MainActor.assumeIsolated {
                guard let self, let parent, self.showing?.nonce == current.nonce,
                      Self.hasConflictingRecognitionSheet(parent) else { return }
                self.dismiss(nonce: current.nonce)
            }
        }
    }

    private static func hasConflictingRecognitionSheet(_ parent: NSWindow) -> Bool {
        guard parent.isVisible, let sheet = parent.attachedSheet else { return false }
        return parent is CaptureDialogHostWindow || parent is RecognisedTablePanel ||
            sheet.identifier == recognitionSheetIdentifier
    }

    private func finish(nonce: UUID, response: NSApplication.ModalResponse) {
        guard let current = showing, current.nonce == nonce else { return }
        showing = nil
        if let monitor = current.monitor { NSEvent.removeMonitor(monitor) }
        current.timer?.invalidate()
        NotificationCenter.default.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: nil)
        current.host.orderOut(nil)
        current.host.close()
        if FrontApps.frontmost() == NSRunningApplication.current { current.giveBack?() }
        current.continuation.resume(returning: Self.choice(for: response))
    }
    static func alert(localize: (String) -> String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = localize("Use Baidu for Captures too?")
        alert.informativeText = localize("If you agree, the area you select with Recognise Text in the Capture Bar is sent to Baidu, as in the viewer. If you don’t, Captures use on-device recognition only. You can change this later in Settings.")
        let agree = alert.addButton(withTitle: localize("Agree and Upload"))
        agree.keyEquivalent = "\r"
        let decline = alert.addButton(withTitle: localize("On-device Only"))
        decline.keyEquivalent = ""
        return alert
    }
}
