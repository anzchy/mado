import AppKit
import Testing
import MadoApplication

@MainActor private func fix3Post(_ app: NSRunningApplication) {
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
        object: NSWorkspace.shared, userInfo: [NSWorkspace.applicationUserInfoKey: app])
}

@MainActor private func fix3RestoreFrontApps() {
    FrontApps.role = FrontApps.systemRole
    FrontApps.frontmost = { NSWorkspace.shared.frontmostApplication }
    FrontApps.give = ViewerRecogniseTableAdapter.giveFront
    FrontApps.note.activated(NSRunningApplication.current)
}

@MainActor private func fix3Apps() throws -> (NSRunningApplication, NSRunningApplication) {
    let dock = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first)
    let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
    return (dock, finder)
}

@Suite(.serialized) struct Issue1253Fix3FrontReturnTests {
    @Test(.timeLimit(.minutes(2)), arguments: [
        (NSApplication.ModalResponse.alertFirstButtonReturn, CaptureConsentChoice.agree),
        (.alertSecondButtonReturn, .decline), (.abort, .dismiss)
    ])
    @MainActor func issue1253Fix3SwitchesToLatestAppForEveryAnswer(
        response: NSApplication.ModalResponse, expected: CaptureConsentChoice) async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, b) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { $0 == NSRunningApplication.current ? .mado : .other }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        #expect(notice.isShowing)
        fix3Post(b)
        let host = try #require(NSApp.windows.first { $0 is CaptureDialogHostWindow && $0.attachedSheet != nil })
        host.endSheet(try #require(host.attachedSheet), returnCode: response)
        #expect(await result.value == expected)
        #expect(given == [b.processIdentifier])
    }

    @Test(.timeLimit(.minutes(2)), arguments: [FrontAppRole.captureHelper, .background])
    @MainActor func issue1253Fix3HelperAndBackgroundDoNotReplaceTheLatestApp(_ ignoredRole: FrontAppRole) async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, b) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { app in
            if app == NSRunningApplication.current { return .mado }
            return app == b ? ignoredRole : .other
        }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        fix3Post(b)
        notice.dismiss(nonce: nonce)
        #expect(await result.value == .dismiss)
        #expect(given == [a.processIdentifier])
    }

    @Test(.timeLimit(.minutes(2)), arguments: [
        (NSApplication.ModalResponse.alertFirstButtonReturn, CaptureConsentChoice.agree),
        (.alertSecondButtonReturn, .decline), (.abort, .dismiss)
    ])
    @MainActor func issue1253Fix3LateMadoActivationReturnsOnce(
        response: NSApplication.ModalResponse, expected: CaptureConsentChoice) async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, _) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { $0 == NSRunningApplication.current ? .mado : .other }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        let host = try #require(NSApp.windows.first { $0 is CaptureDialogHostWindow && $0.attachedSheet != nil })
        host.endSheet(try #require(host.attachedSheet), returnCode: response)
        #expect(await result.value == expected)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(given == [a.processIdentifier, a.processIdentifier])
    }

    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1253Fix3ActivationAfterBoundAndNewHostStayPut() async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, _) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { $0 == NSRunningApplication.current ? .mado : .other }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let first = CaptureConsentNotice()
        let firstNonce = UUID()
        let firstResult = Task { await first.present(nonce: firstNonce) }
        for _ in 0..<100 where !first.isShowing { await Task.yield() }
        first.dismiss(nonce: firstNonce)
        #expect(await firstResult.value == .dismiss)
        let second = CaptureConsentNotice()
        let secondNonce = UUID()
        let secondResult = Task { await second.present(nonce: secondNonce) }
        for _ in 0..<100 where !second.isShowing { await Task.yield() }
        #expect(second.isShowing)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(given == [a.processIdentifier], "the first notice cannot pull focus during the second")
        second.dismiss(nonce: secondNonce)
        #expect(await secondResult.value == .dismiss)
        try await Task.sleep(for: .seconds(1.2))
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(given == [a.processIdentifier, a.processIdentifier], "after the bound, focus stays put")
    }

    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1253Fix3TableHostRevokesOldNoticeWatch() async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, _) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { $0 == NSRunningApplication.current ? .mado : .other }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        notice.dismiss(nonce: nonce)
        #expect(await result.value == .dismiss)
        let host = CaptureTableHostWindow()
        defer { host.close() }
        let table = ViewerRecogniseTableAdapter(captureHost: host)
        table.presentCaptureHost()
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(given == [a.processIdentifier])
        table.dismissCaptureHost(givingFrontBack: false)
    }

    @Test(.timeLimit(.minutes(2))) @MainActor
    func issue1253Fix3TableDialogDisplacingNoticeOwnsFocus() async throws {
        _ = NSApplication.shared
        defer { fix3RestoreFrontApps() }
        let (a, _) = try fix3Apps()
        var given: [pid_t] = []
        FrontApps.role = { $0 == NSRunningApplication.current ? .mado : .other }
        FrontApps.frontmost = { a }
        FrontApps.give = { app in { given.append(app.processIdentifier) } }
        let notice = CaptureConsentNotice()
        let nonce = UUID()
        let result = Task { await notice.present(nonce: nonce) }
        for _ in 0..<100 where !notice.isShowing { await Task.yield() }
        #expect(notice.isShowing)
        let host = CaptureTableHostWindow()
        defer { host.close() }
        host.makeKeyAndOrderFront(nil)
        let table = ViewerRecogniseTableAdapter.consentAlert(host: "example.com")
        table.beginSheetModal(for: host) { _ in }
        await Task.yield()
        #expect(await result.value == .dismiss)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(given.isEmpty)
        host.endSheet(table.window, returnCode: .abort)
    }
}
