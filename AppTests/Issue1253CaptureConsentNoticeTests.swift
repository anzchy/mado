import AppKit
import Testing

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
}

private final class Fix1DialogCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    func read() -> Int { lock.withLock { value } }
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
    let extraSheets = Fix1DialogCount()
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name("NSWindowDidBeginSheetNotification"),
        object: nil, queue: nil) { event in
        guard let parent = event.object as? NSWindow, parent !== host else { return }
        extraSheets.add()
        Task { @MainActor in notice.dismiss(nonce: nonce) }
    }
    let result = await notice.present(nonce: nonce)
    NotificationCenter.default.removeObserver(observer)
    host.endSheet(table.window, returnCode: .abort)
    host.orderOut(nil)
    host.close()
    #expect(result == .dismiss)
    #expect(extraSheets.read() == 0)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix1TableSheetStartingDismissesNotice() async {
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
