import AppKit
import MadoApplication

@MainActor final class CaptureConsentNotice {
    static let shared = CaptureConsentNotice()
    private struct Showing {
        let nonce: UUID
        let host: NSWindow
        let alert: NSAlert
        let monitor: Any?
        let giveBack: (@MainActor () -> Void)?
        let continuation: CheckedContinuation<CaptureConsentChoice, Never>
    }
    private var showing: Showing?
    var isShowing: Bool { showing != nil }

    static func makeHost() -> NSWindow {
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 1),
                            styleMask: [.titled], backing: .buffered, defer: false)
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

    func present(nonce: UUID, handedOffFront: NSRunningApplication? = nil) async -> CaptureConsentChoice {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: .dismiss); return }
                if let old = showing { dismiss(nonce: old.nonce) }
                let front = FrontApps.note.noteAtHostUp(frontmost: FrontApps.frontmost(),
                                                      handedOff: handedOffFront)
                let giveBack = front.map(FrontApps.give)
                let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 1),
                                    styleMask: [.titled], backing: .buffered, defer: false)
                host.title = ""
                host.isReleasedWhenClosed = false
                host.isOpaque = false
                host.backgroundColor = .clear
                host.alphaValue = 0.01
                host.center()
                let alert = Self.alert(localize: { String(localized: String.LocalizationValue($0)) })
                let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let escape = event.keyCode == 53
                    let close = event.modifierFlags.contains(.command) &&
                        event.charactersIgnoringModifiers?.lowercased() == "w"
                    if escape || close {
                        self?.dismiss(nonce: nonce)
                        return nil
                    }
                    return event
                }
                showing = Showing(nonce: nonce, host: host, alert: alert, monitor: monitor,
                                  giveBack: giveBack, continuation: continuation)
                CaptureOwnActivation.note()
                host.makeKeyAndOrderFront(nil)
                NSApp.activate()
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

    private func finish(nonce: UUID, response: NSApplication.ModalResponse) {
        guard let current = showing, current.nonce == nonce else { return }
        showing = nil
        if let monitor = current.monitor { NSEvent.removeMonitor(monitor) }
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
