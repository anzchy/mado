import AppKit
import MadoApplication

@MainActor final class CaptureConsentNotice {
    static func choice(for response: NSApplication.ModalResponse) -> CaptureConsentChoice { .dismiss }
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
