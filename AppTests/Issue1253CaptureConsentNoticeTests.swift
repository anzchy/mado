import AppKit
import Testing
import MadoApplication

// Pinned page 38 d09ab1dc3e1ab6fdf70c7467fd5dc67acab8e227408fc45e74cd3d90c18bf51d.
@MainActor @Test(.timeLimit(.minutes(3)), arguments: ["zh-Hans", "en"])
func issue1253CaptureNoticeMatchesPinnedCopyAndButtonOrder(_ locale: String) throws {
    let catalog = try captureCatalog(locale)
    let alert = CaptureConsentNotice.alert(localize: { catalog[$0] ?? $0 })
    let chinese = locale == "zh-Hans"
    #expect(alert.messageText == (chinese ? "截图也用百度识别文字？" : "Use Baidu for Captures too?"))
    #expect(alert.informativeText == (chinese
        ? "同意后，你在截图工具条用「识别文字」框选的区域会发送给百度，和查看器里一样。不同意时，截图只用本机识别。以后可以在设置里更改。"
        : "If you agree, the area you select with Recognise Text in the Capture Bar is sent to Baidu, as in the viewer. If you don’t, Captures use on-device recognition only. You can change this later in Settings."))
    #expect(alert.buttons.map(\.title) == (chinese
        ? ["同意并上传", "只用本机识别"] : ["Agree and Upload", "On-device Only"]))
    #expect(alert.buttons.first?.keyEquivalent == "\r")
    #expect(alert.buttons.last?.keyEquivalent != "\u{1b}")
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253NoticeEscapeIsUnansweredNotDeclined() {
    #expect(CaptureConsentNotice.choice(for: .alertFirstButtonReturn) == .agree)
    #expect(CaptureConsentNotice.choice(for: .alertSecondButtonReturn) == .decline)
    #expect(CaptureConsentNotice.choice(for: .abort) == .dismiss)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1NoticeUsesNonactivatingKeyFloatingHost() {
    let host = CaptureConsentNotice.makeHost()
    defer { host.close() }
    #expect(host is NSPanel && host.styleMask.contains(.nonactivatingPanel) &&
            host.level == .floating && host.canBecomeKey && !host.canBecomeMain &&
            !host.hidesOnDeactivate)
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: .mado))
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: .other) == false)
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: .captureHelper) == false)
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: .background) == false)
    #expect(ViewerRecogniseTableAdapter.hostActivatesMado(frontmost: nil))
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1ExistingTableSheetPreventsNotice() async {
    let host = CaptureTableHostWindow()
    host.makeKeyAndOrderFront(nil)
    let table = NSAlert()
    table.addButton(withTitle: "Cancel")
    table.beginSheetModal(for: host) { _ in }
    #expect(host.attachedSheet != nil)
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let resultTask = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 { await Task.yield() }
    let showed = notice.isShowing
    if showed { notice.dismiss(nonce: nonce) }
    let result = await resultTask.value
    host.endSheet(table.window, returnCode: .abort)
    host.orderOut(nil)
    host.close()
    #expect(result == .dismiss)
    #expect(!showed)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1TableSheetStartingDismissesNotice() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    #expect(notice.isShowing)
    let host = CaptureTableHostWindow()
    host.makeKeyAndOrderFront(nil)
    let table = NSAlert()
    table.addButton(withTitle: "Cancel")
    table.beginSheetModal(for: host) { _ in }
    await Task.yield()
    let dismissed = !notice.isShowing
    if !dismissed { notice.dismiss(nonce: nonce) }
    #expect(await result.value == .dismiss)
    #expect(dismissed)
    host.endSheet(table.window, returnCode: .abort)
    host.orderOut(nil)
    host.close()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1ExistingFullConsentSheetPreventsNotice() async {
    _ = NSApplication.shared
    let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                            styleMask: [.titled], backing: .buffered, defer: false)
    settings.isReleasedWhenClosed = false
    settings.makeKeyAndOrderFront(nil)
    let full = CloudRecognitionSettingsGroup.consentAlert(localize: { $0 }, openURL: { _ in })
    full.beginSheetModal(for: settings) { _ in }
    let notice = CaptureConsentNotice()
    let result = await notice.present(nonce: UUID())
    #expect(result == .dismiss)
    #expect(!notice.isShowing)
    settings.endSheet(full.window, returnCode: .abort)
    settings.orderOut(nil)
    settings.close()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1FullConsentSheetStartingDismissesNotice() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    #expect(notice.isShowing)
    let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                            styleMask: [.titled], backing: .buffered, defer: false)
    settings.isReleasedWhenClosed = false
    settings.makeKeyAndOrderFront(nil)
    let full = CloudRecognitionSettingsGroup.consentAlert(localize: { $0 }, openURL: { _ in })
    full.beginSheetModal(for: settings) { _ in }
    await Task.yield()
    let dismissed = !notice.isShowing
    if !dismissed { notice.dismiss(nonce: nonce) }
    #expect(await result.value == .dismiss)
    #expect(dismissed)
    settings.endSheet(full.window, returnCode: .abort)
    settings.orderOut(nil)
    settings.close()
}

private final class Fix1CloseCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    func read() -> Int { lock.withLock { count } }
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1NoticeClosesAndOrdersOutForEveryChoice() async throws {
    _ = NSApplication.shared
    let cases: [(NSApplication.ModalResponse, CaptureConsentChoice)] = [
        (.alertFirstButtonReturn, .agree), (.alertSecondButtonReturn, .decline), (.abort, .dismiss)
    ]
    for (response, expected) in cases {
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        let host = try #require(NSApp.windows.first {
            $0 is CaptureDialogHostWindow && $0.attachedSheet != nil
        })
        let closed = Fix1CloseCount()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
            object: host, queue: nil) { _ in closed.add() }
        if let sheet = host.attachedSheet { host.endSheet(sheet, returnCode: response) }
        #expect(await result.value == expected)
        NotificationCenter.default.removeObserver(observer)
        #expect(!host.isVisible && host.attachedSheet == nil && closed.read() == 1)
    }
}
