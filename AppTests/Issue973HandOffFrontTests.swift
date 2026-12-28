import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// #973 fix2 r1. gpt H1: a Mado launched by the table hand-off starts with the capture helper in front and has seen no
// app before it, so Cancel gave nothing back; the request now names the app the user was in when the capture
// started, and Mado gives the front to it when the helper is in front. opus M1: an app that is not a regular app (a
// system prompt, Spotlight, a menu-bar agent) is never the noted app. opus M2: the adapter's defaults go through
// FrontApps, which launch starts on NSWorkspace's activations.

private func role973R1(_ app: App973) -> FrontAppRole {
    switch app.name {
    case "Mado": .mado
    case "Mado Capture Bar": .captureHelper
    case "UserNotificationCenter": .background
    default: .other
    }
}

/// The #878 rig with the production remember/watch factories; the apps a request can name are found by bundle ID.
@MainActor private final class Front973R1 {
    let note = FrontAppNote<App973>(role: role973R1)
    var frontmost: App973?
    var activate: (@MainActor (App973) -> Void)?
    var running: [String: App973] = [:]
    let rig: Rig878Run

    init(_ rig: Rig878Run) {
        self.rig = rig
        rig.adapter.rememberFrontmostApp = ViewerRecogniseTableAdapter.remembering(note,
            frontmost: { [unowned self] in frontmost },
            resolve: { [unowned self] front in running[front.bundleID] },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
        rig.adapter.watchFrontmostApps = ViewerRecogniseTableAdapter.watching(note,
            subscribe: { [unowned self] report in
                activate = report
                return { [unowned self] in activate = nil }
            },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
    }

    /// A running app; its name stands for its bundle ID.
    func app(_ name: String) -> App973 {
        if let app = running[name] { return app }
        let app = App973(name)
        running[name] = app
        return app
    }

    func named(_ name: String) -> CaptureTableRequest.FrontApp {
        _ = app(name)
        return CaptureTableRequest.FrontApp(bundleID: name, processID: 1)
    }

    func becomesActive(_ name: String) {
        let app = app(name)
        note.activated(app)
        frontmost = app
        activate?(app)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1ColdSetupGivesTheFrontToTheAppTheRequestNames() async throws {
    // Mado launched by the hand-off: the first app it sees is the helper.
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973R1(rig)
    front.becomesActive("Mado Capture Bar")
    try await rig.send(.setup, frontApp: front.named("Warp"))
    front.becomesActive("Mado")
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Warp"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1ColdImageGivesTheFrontToTheAppTheRequestNames() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973R1(rig)
    front.becomesActive("Mado Capture Bar")
    try await rig.send(.image, image: try png878(), frontApp: front.named("Google Chrome"))
    #expect(rig.guides.count == 1, "Cloud Recognition is off")
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Google Chrome"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1WarmTheRequestsAppComesBeforeTheNote() async throws {
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973R1(rig)
    front.becomesActive("Finder")
    front.becomesActive("Mado Capture Bar")
    try await rig.send(.setup, frontApp: front.named("Warp"))
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Warp"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1ARequestNamingMadoGivesNothingBack() async throws {
    // ⌃⌥5 from Mado's own viewer, Mado knowing no app before (a fresh note).
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973R1(rig)
    front.becomesActive("Mado Capture Bar")
    try await rig.send(.setup, frontApp: front.named("Mado"))
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show"])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1TheNoteWeighsTheRequestsApp() {
    let note = FrontAppNote<App973>(role: role973R1)
    let (warp, finder, chrome) = (App973("Warp"), App973("Finder"), App973("Google Chrome"))
    let (helper, mado, prompt) = (App973("Mado Capture Bar"), App973("Mado"), App973("UserNotificationCenter"))
    note.activated(finder)
    note.activated(helper)
    #expect(note.noteAtHostUp(frontmost: helper, handedOff: warp) === warp, "the helper in front: the request's app")
    #expect(note.noteAtHostUp(frontmost: nil, handedOff: warp) === warp, "nothing in front: the request's app")
    #expect(note.noteAtHostUp(frontmost: prompt, handedOff: warp) === warp, "a system prompt in front")
    #expect(note.noteAtHostUp(frontmost: chrome, handedOff: warp) === chrome, "the user moved on before host-up")
    #expect(note.noteAtHostUp(frontmost: mado, handedOff: warp) == nil, "the user is in Mado")
    #expect(note.noteAtHostUp(frontmost: helper, handedOff: mado) == nil, "the capture started in Mado")
    #expect(note.noteAtHostUp(frontmost: helper, handedOff: prompt) === finder, "never a background app")
    #expect(note.noteAtHostUp(frontmost: helper, handedOff: helper) === finder)
    #expect(note.noteAtHostUp(frontmost: helper) === finder, "no app named: the app before the helper")
    #expect(note.noteAtHostUp(frontmost: prompt) === finder)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1AnAppThatIsNotARegularAppIsNeverNoted() {
    // opus M1: space-d, a TCC prompt (UserNotificationCenter) took the front while the host was up.
    #expect(FrontAppRole.of(bundleIdentifier: "com.apple.UserNotificationCenter", isCurrent: false, isRegular: false)
            == .background)
    #expect(FrontAppRole.of(bundleIdentifier: "com.apple.Spotlight", isCurrent: false, isRegular: false) == .background)
    #expect(FrontAppRole.of(bundleIdentifier: CaptureBarIdentity.bundleID, isCurrent: false, isRegular: false)
            == .captureHelper)
    #expect(FrontAppRole.of(bundleIdentifier: "io.github.anzchy.mado", isCurrent: true, isRegular: false) == .mado)
    #expect(FrontAppRole.of(bundleIdentifier: "dev.warp.Warp-Stable", isCurrent: false, isRegular: true) == .other)
    let note = FrontAppNote<App973>(role: role973R1)
    let (warp, prompt) = (App973("Warp"), App973("UserNotificationCenter"))
    note.activated(warp)
    note.activated(prompt)
    #expect(note.noteAtHostUp(frontmost: prompt) === warp)
    #expect(!note.replacesNote(prompt), "a prompt's activation while the host is up does not replace the note")
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1TheHelperNamesTheAppBeforeItTakesTheFront() async throws {
    let warp = CaptureTableRequest.FrontApp(bundleID: "dev.warp.Warp-Stable", processID: 4242)
    #expect(CaptureTableSender.noting(bundleID: "dev.warp.Warp-Stable", processID: 4242, isHelper: false,
                                      isRegular: true, previous: nil) == warp)
    #expect(CaptureTableSender.noting(bundleID: CaptureBarIdentity.bundleID, processID: 9, isHelper: true,
                                      isRegular: false, previous: warp) == warp, "the helper in front for the selection")
    #expect(CaptureTableSender.noting(bundleID: "com.apple.Spotlight", processID: 8, isHelper: false,
                                      isRegular: false, previous: warp) == warp)
    #expect(CaptureTableSender.noting(bundleID: nil, processID: 7, isHelper: false, isRegular: true,
                                      previous: warp) == warp, "an app with no bundle ID cannot be named")
    let chrome = CaptureTableRequest.FrontApp(bundleID: "com.google.Chrome", processID: 777)
    #expect(CaptureTableSender.noting(bundleID: "com.google.Chrome", processID: 777, isHelper: false,
                                      isRegular: true, previous: warp) == chrome, "the user moved on")

    // Each request the sender writes names it, through the App Group file store.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("issue973r1-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FileCaptureTableHandoff(directory: directory)
    let sender = CaptureTableSender(store: store, wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    sender.frontApp = { warp }
    #expect(await sender.send(.setup, image: nil) == nil)
    #expect(try #require(store.take()).request.frontApp == warp)
    #expect(await sender.sendImage(Data([0x89, 0x50, 0x4E, 0x47]), visibleFrame: .zero, clipboardCount: 0) == nil)
    #expect(try #require(store.take()).request.frontApp == warp)
}

/// Puts FrontApps' seams back and leaves the note as Mado's own activation leaves it.
@MainActor private func restoreFrontApps973R1() {
    FrontApps.role = FrontApps.systemRole
    FrontApps.frontmost = { NSWorkspace.shared.frontmostApplication }
    FrontApps.give = ViewerRecogniseTableAdapter.giveFront
    FrontApps.note.activated(NSRunningApplication.current)
}

@MainActor private func postActivation973R1(_ app: NSRunningApplication) {
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification,
                                               object: NSWorkspace.shared,
                                               userInfo: [NSWorkspace.applicationUserInfoKey: app])
}

/// Runs the real launch hook (as #359's tests do), then closes the windows it opened and restores the main menu.
@MainActor private func launch973R1() {
    _ = NSApplication.shared
    let delegate = AppDelegate()
    delegate.updates = nil
    let previousMenu = NSApp.mainMenu
    let existing = Set(NSApp.windows.map(\.windowNumber))
    delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
    NSApp.windows.filter { !existing.contains($0.windowNumber) }.forEach { $0.close() }
    NSApp.mainMenu = previousMenu
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973R1LaunchStartsTheNoteOnWorkspaceActivations() {
    // opus M2: without FrontApps.start() at launch, a helper in front at host-up gives nothing back.
    defer { restoreFrontApps973R1() }
    let mado = NSRunningApplication.current
    #expect(FrontApps.systemRole(mado) == .mado)
    launch973R1()
    #expect(FrontApps.started, "AppDelegate starts the note at launch")
    FrontApps.role = { _ in .other }
    postActivation973R1(mado)
    FrontApps.role = { _ in .captureHelper }
    #expect(FrontApps.note.noteAtHostUp(frontmost: mado) === mado, "the note saw the activation NSWorkspace posted")
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973R1TheAdaptersDefaultsGoThroughFrontApps() throws {
    defer { restoreFrontApps973R1() }
    let mado = NSRunningApplication.current
    let pid = mado.processIdentifier
    var given: [pid_t] = []
    FrontApps.give = { app in { given.append(app.processIdentifier) } }
    let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 1), styleMask: [.borderless],
                        backing: .buffered, defer: true)
    host.isReleasedWhenClosed = false
    defer { host.close() }
    let adapter = ViewerRecogniseTableAdapter(captureHost: host)

    // The note: the app seen before, the helper in front at host-up.
    FrontApps.role = { _ in .other }
    FrontApps.note.activated(mado)
    FrontApps.role = { _ in .captureHelper }
    FrontApps.frontmost = { mado }
    adapter.rememberFrontmostApp(nil)?()
    #expect(given == [pid])

    // The request's app, found by its process and bundle ID (the Dock: always running, with a bundle ID).
    FrontApps.role = { _ in .mado }
    FrontApps.note.activated(mado)
    FrontApps.frontmost = { nil }
    FrontApps.role = { _ in .other }
    let dock = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first)
    adapter.rememberFrontmostApp(CaptureTableRequest.FrontApp(bundleID: "com.apple.dock",
                                                              processID: dock.processIdentifier))?()
    #expect(given == [pid, dock.processIdentifier])
    let named = adapter.rememberFrontmostApp(CaptureTableRequest.FrontApp(bundleID: "not.this.app",
                                                                           processID: dock.processIdentifier))
    #expect(named == nil, "a process that is another app now is not named")

    // The watch, over NSWorkspace's activations.
    var back: (@MainActor () -> Void)?
    let stop = adapter.watchFrontmostApps { back = $0 }
    postActivation973R1(mado)
    stop()
    let giveBack = try #require(back, "the watch saw the activation NSWorkspace posted")
    giveBack()
    #expect(given == [pid, dock.processIdentifier, pid])
}
