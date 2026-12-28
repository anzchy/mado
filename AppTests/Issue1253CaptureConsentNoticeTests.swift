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

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix4NoticeAllowsQuitAndCleansUp() async throws {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let beats = Fix1CloseCount()
    let result = Task { await notice.present(nonce: nonce, beat: { beats.add() }) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let host = try #require(NSApp.windows.first { $0 is CaptureDialogHostWindow && $0.attachedSheet != nil })
    let sheet = try #require(host.attachedSheet)
    #expect(!host.preventsApplicationTerminationWhenModal)
    #expect(!sheet.preventsApplicationTerminationWhenModal)
    NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
    for _ in 0..<100 where notice.isShowing { await Task.yield() }
    let stoppedOnQuit = !notice.isShowing && host.attachedSheet == nil && !host.isVisible
    if !stoppedOnQuit { notice.dismiss(nonce: nonce) }
    #expect(await result.value == .dismiss)
    #expect(stoppedOnQuit)
    let count = beats.read()
    try await Task.sleep(for: .seconds(1.2))
    #expect(beats.read() == count)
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

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix2UnrelatedSheetDoesNotBlockOrDismissNotice() async {
    _ = NSApplication.shared
    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                         styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    other.makeKeyAndOrderFront(nil)
    let unrelated = NSAlert()
    unrelated.addButton(withTitle: "Close")
    unrelated.beginSheetModal(for: other) { _ in }
    #expect(other.attachedSheet != nil)

    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let showedWithOtherSheet = notice.isShowing

    other.endSheet(unrelated.window, returnCode: .abort)
    other.orderOut(nil)
    other.close()
    await Task.yield()
    let remainedAfterOtherSheet = notice.isShowing
    notice.dismiss(nonce: nonce)
    #expect(await result.value == .dismiss)
    #expect(showedWithOtherSheet)
    #expect(remainedAfterOtherSheet)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix2UnrelatedSheetBeginningDoesNotDismissNotice() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let started = notice.isShowing

    let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                         styleMask: [.titled], backing: .buffered, defer: false)
    other.isReleasedWhenClosed = false
    other.makeKeyAndOrderFront(nil)
    let unrelated = NSAlert()
    unrelated.addButton(withTitle: "Close")
    unrelated.beginSheetModal(for: other) { _ in }
    let remained = notice.isShowing
    other.endSheet(unrelated.window, returnCode: .abort)
    other.orderOut(nil)
    other.close()
    notice.dismiss(nonce: nonce)
    #expect(await result.value == .dismiss)
    #expect(started)
    #expect(remained)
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

@MainActor @Test(.timeLimit(.minutes(2)), arguments: ["consent", "setup", "working"])
func issue1253Fix2ViewerTableDialogsExcludeNoticeOnlyWhileOpen(_ kind: String) async {
    _ = NSApplication.shared
    let viewer = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    viewer.isReleasedWhenClosed = false
    viewer.makeKeyAndOrderFront(nil)
    let table: NSAlert
    switch kind {
    case "consent": table = ViewerRecogniseTableAdapter.consentAlert(host: "example.com")
    case "setup": table = ViewerRecogniseTableAdapter.setupAlert(.connectService, waiting: false)
    default: table = ViewerRecogniseTableAdapter.workingAlert()
    }
    table.beginSheetModal(for: viewer) { _ in }
    let blocked = CaptureConsentNotice()
    let blockedChoice = await blocked.present(nonce: UUID())
    #expect(blockedChoice == .dismiss && !blocked.isShowing)

    viewer.endSheet(table.window, returnCode: .abort)
    viewer.orderOut(nil)
    viewer.close()
    let next = CaptureConsentNotice()
    let nonce = UUID()
    let nextChoice = Task { await next.present(nonce: nonce) }
    for _ in 0..<100 where !next.isShowing { await Task.yield() }
    let showedAfterEnd = next.isShowing
    next.dismiss(nonce: nonce)
    #expect(await nextChoice.value == .dismiss)
    #expect(showedAfterEnd)
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix2ViewerTableDialogStartingDismissesNotice() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice()
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let started = notice.isShowing
    let viewer = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
    viewer.isReleasedWhenClosed = false
    viewer.makeKeyAndOrderFront(nil)
    let table = ViewerRecogniseTableAdapter.consentAlert(host: "example.com")
    table.beginSheetModal(for: viewer) { _ in }
    await Task.yield()
    let dismissed = !notice.isShowing
    if !dismissed { notice.dismiss(nonce: nonce) }
    #expect(await result.value == .dismiss)
    #expect(started && dismissed)
    viewer.endSheet(table.window, returnCode: .abort)
    viewer.orderOut(nil)
    viewer.close()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix2TableRequestWithoutDialogLeavesNoticeUp() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice.shared
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let started = notice.isShowing
    let store = Store878()
    let host = CaptureTableHostWindow()
    let receiver = CaptureTableReceiver(store: store, host: host)
    receiver.setupStep = { nil }
    store.write(CaptureTableRequest(kind: .setup, createdAt: Date()), image: nil)
    receiver.receive()
    await receiver.setupTask?.value
    let remained = notice.isShowing
    notice.dismiss(nonce: nonce)
    #expect(await result.value == .dismiss)
    #expect(started && remained)
    host.close()
}

@MainActor @Test(.timeLimit(.minutes(2))) func issue1253Fix2SettingsCaptureAnswerSheetLeavesNoticeUp() async {
    _ = NSApplication.shared
    let notice = CaptureConsentNotice.shared
    let nonce = UUID()
    let result = Task { await notice.present(nonce: nonce) }
    for _ in 0..<100 where !notice.isShowing { await Task.yield() }
    let started = notice.isShowing
    let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                            styleMask: [.titled], backing: .buffered, defer: false)
    settings.isReleasedWhenClosed = false
    settings.makeKeyAndOrderFront(nil)
    let captureAnswer = CaptureConsentNotice.alert(localize: { $0 })
    CloudRecognitionSettingsEnvironment.live.presentConsent(settings, captureAnswer) { _ in }
    await Task.yield()
    let remained = notice.isShowing
    settings.endSheet(captureAnswer.window, returnCode: .abort)
    settings.orderOut(nil)
    settings.close()
    notice.dismiss(nonce: nonce)
    #expect(await result.value == .dismiss)
    #expect(started && remained)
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
