import AppKit
import MadoApplication

@MainActor final class CaptureConsentNotice {
    static func alert(localize: (String) -> String) -> NSAlert { NSAlert() }
}
