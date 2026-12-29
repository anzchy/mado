import AppKit
import Testing
import MadoApplication

// #1273 fix1 F1: after a marked launch (a table request started Mado), the viewer stays held while Mado activates
// for the table path itself: a click on a dialog it put up, the result panel it brought forward, Settings opened by
// the dialog's Set Up. A note is not left behind when Mado was already active, so the user's next activation still
// counts. Opening Mado (a reopen: the Dock, Finder, 打开 Mado) shows the viewer in every state.

@MainActor private final class Clock1273F1 { var now: TimeInterval = 100 }

/// A marked launch of a test AppDelegate, its table receiver rig, and one injected clock for both.
@MainActor private final class Launch1273F1 {
    let clock = Clock1273F1()
    let delegate = AppDelegate()
    let updates = FakeUpdatePort()
    let rig: Rig878Run
    private let existing = Set(NSApp.windows.map(\.windowNumber))

    init(_ rig: Rig878Run, madoActive: Bool = false) {
        self.rig = rig
        let clock = clock
        let own = CaptureOwnActivation(clock: { clock.now })
        delegate.updates = updates
        delegate.activationClock = { clock.now }
        delegate.ownActivation = own
        rig.adapter.ownActivation = own
        rig.adapter.isMadoActive = { madoActive }
        delegate.issue1273BeginMarkedLaunchForTest()
    }

    /// The request arrives and its checks and run finish; no fixed wait.
    func send(_ kind: CaptureTableRequest.Kind, image: Data? = nil) async throws {
        rig.store.write(CaptureTableRequest(kind: kind, createdAt: Date().addingTimeInterval(-1)), image: image)
        rig.receiver.receive()
        try await settle()
    }

    func settle() async throws {
        await rig.receiver.setupTask?.value
        var seen: Task<Void, Never>?
        while let task = rig.adapter.runTask, task != seen {
            seen = task
            await task.value
        }
    }

    /// Mado becomes active at `time` (seconds on the launch's clock; the launch was at 100).
    func activate(at time: TimeInterval) {
        clock.now = time
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
    }

    func reopen() {
        _ = (delegate as NSApplicationDelegate).applicationShouldHandleReopen?(NSApp, hasVisibleWindows: true)
    }

    var viewers: [NSWindow] {
        NSApp.windows.filter { !existing.contains($0.windowNumber) && $0.windowController is CanvasWindowController }
    }

    /// The viewer is held: not shown, no viewer window, updates not started.
    var held: Bool { delegate.issue1273ViewerHeldForTest && viewers.isEmpty && updates.startCount == 0 }
    var shown: Bool {
        !delegate.issue1273ViewerHeldForTest && viewers.filter(\.isVisible).count == 1 && updates.startCount == 1
    }

    func close() {
        NSApp.windows.filter { !existing.contains($0.windowNumber) && $0 !== rig.host }.forEach { $0.close() }
        rig.close()
    }
}

// #672: every async or AppKit test has a limit, a guard against a hang only; no case is decided by time. The
// suite carries it so the recorded test lines stay as they were at RED.
@Suite(.timeLimit(.minutes(3))) struct Issue1273Fix1OwnActivationTests {
@MainActor @Test func issue1273Fix1ClickOnTheSetupDialogKeepsTheViewerHeld() async throws {
    let launch = Launch1273F1(Rig878Run(key: nil))
    defer { launch.close() }
    try await launch.send(.setup)
    try #require(launch.rig.guides.count == 1)

    launch.activate(at: 100.5)
    #expect(launch.held, "a click on the setup dialog activates Mado; that is not the user opening it")
    launch.activate(at: 102.9)
    #expect(launch.held, "still Mado's own while the dialog is up, later in the window too")

    launch.reopen()
    #expect(launch.shown, "opening Mado with the dialog up shows the viewer")
}

@MainActor @Test func issue1273Fix1SettingsFromSetUpKeepsTheViewerHeld() async throws {
    // Settings' activation while the waiting dialog is up.
    let waiting = Launch1273F1(Rig878Run(key: nil))
    defer { waiting.close() }
    try await waiting.send(.setup)
    waiting.clock.now = 100.2
    waiting.rig.answerGuide?(true)
    try #require(waiting.rig.opened == [.connectService])
    waiting.activate(at: 100.4)
    #expect(waiting.held, "Settings opened by Set Up activates Mado itself")
    waiting.reopen()
    #expect(waiting.shown, "opening Mado with Settings and the waiting dialog up shows the viewer")

    // Settings' activation arriving after the waiting dialog is gone.
    let late = Launch1273F1(Rig878Run(key: nil))
    defer { late.close() }
    try await late.send(.setup)
    late.clock.now = 100.2
    late.rig.answerGuide?(true)
    late.rig.answerGuide?(false)
    try await late.settle()
    late.activate(at: 100.6)
    #expect(late.held, "the table path noted Settings' activation before opening it")
    late.reopen()
    #expect(late.shown, "opening Mado with Settings up shows the viewer")
}

@MainActor @Test func issue1273Fix1NoNoteIsLeftWhenMadoIsAlreadyActive() async throws {
    let launch = Launch1273F1(Rig878Run(key: nil), madoActive: true)
    defer { launch.close() }
    try await launch.send(.setup)
    launch.clock.now = 100.2
    launch.rig.answerGuide?(true)
    try #require(launch.rig.opened == [.connectService])
    launch.rig.answerGuide?(false)
    try await launch.settle()
    launch.activate(at: 100.6)
    #expect(launch.shown, "no activation followed Set Up, so the user's activation is the user's")
}

@MainActor @Test func issue1273Fix1CancelThenUserActivationInsideAndAfterTheWindow() async throws {
    let inside = Launch1273F1(Rig878Run(key: nil))
    defer { inside.close() }
    try await inside.send(.setup)
    inside.rig.answerGuide?(false)
    try await inside.settle()
    inside.activate(at: 102.5)
    #expect(inside.shown, "after Cancel, the user activating Mado within 3 s shows the viewer")

    let after = Launch1273F1(Rig878Run(key: nil))
    defer { after.close() }
    try await after.send(.setup)
    after.rig.answerGuide?(false)
    try await after.settle()
    after.activate(at: 103.5)
    #expect(after.held, "after the window, an activation alone does not (#1252)")
    after.reopen()
    #expect(after.shown, "opening Mado shows it")
}

@MainActor @Test func issue1273Fix1ResultPanelKeepsTheViewerHeld() async throws {
    let launch = Launch1273F1(Rig878Run())
    defer { launch.close() }
    launch.clock.now = 100.2
    try await launch.send(.image, image: try png878())
    try #require(launch.rig.adapter.panel != nil)
    #expect(launch.rig.activations == 1)

    launch.activate(at: 100.4)
    #expect(launch.held, "the result panel's activation is Mado's own")
    launch.activate(at: 102)
    #expect(launch.held, "a click on the result panel it put up is Mado's own too")

    launch.reopen()
    #expect(launch.shown, "opening Mado with the result panel up shows the viewer")
}
}
