import AppKit
import MadoApplication
import MadoInfrastructure

/// #878 WI-3 stub: Mado's side of 截图并识别表格.
@MainActor final class CaptureTableReceiver {
    let store: (any CaptureTableHandoffPort)?
    let adapter: ViewerRecogniseTableAdapter
    var setupStep: @MainActor () async -> TableRecognitionSetupStep? = { nil }
    var post: @MainActor (String) -> Void = { _ in }
    private(set) var setupTask: Task<Void, Never>?

    init(store: (any CaptureTableHandoffPort)? = nil, host: NSWindow = NSWindow()) {
        self.store = store
        adapter = ViewerRecogniseTableAdapter(captureHost: host)
    }

    func receive() {}
}
