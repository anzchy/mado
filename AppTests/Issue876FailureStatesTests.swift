import AppKit
import Testing
import MadoApplication

@MainActor @Test(.timeLimit(.minutes(3)))
func issue876EachFailureHasState41MessageAndExplicitNextSteps() throws {
    _ = NSApplication.shared
    let cases: [(RecogniseTableState, String, [String])] = [
        (.failed(.keyRejected), "The service doesn't accept this key", ["Open Settings", "Retry", "Recognise Text Only (On-device)"]),
        (.failed(.noTable), "No table found", ["Select Again", "Retry", "Recognise Text Only (On-device)"]),
        (.failed(.incomplete), "Incomplete result", ["Select Again", "Retry", "Recognise Text Only (On-device)"]),
        (.failed(.offline), "Can't connect to the internet", ["Retry", "Open Settings", "Recognise Text Only (On-device)"]),
        (.notSent(.imageTooLarge), "This image is too large", ["Select Again", "Recognise Text Only (On-device)"]),
    ]
    for (state, title, actions) in cases {
        let alert = try #require(ViewerRecogniseTableAdapter.noticeAlert(for: state))
        #expect(alert.messageText == title)
        #expect(alert.buttons.map(\.title) == actions + ["Cancel"])
        #expect(alert.buttons.last?.keyEquivalent == "\u{1b}")
        #expect(alert.informativeText.contains("table") || alert.informativeText.contains("image"))
        #expect(!alert.informativeText.contains("Table recognised"))
        if state == .failed(.keyRejected) || state == .failed(.noTable) || state == .failed(.incomplete) {
            #expect(!alert.informativeText.contains("was not sent"))
        }
    }
}
