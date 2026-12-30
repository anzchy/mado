import AppKit
import Darwin
import Testing
import MadoApplication
import MadoInfrastructure

// #1290 fix1: a Capture the user started before the quit is finished, not cut off and not cancelled, and nothing else
// is written or shown once the quit started. Each child case runs the helper's real quit (`CaptureHelperTermination`,
// `CaptureBarCollapseController`, `CaptureBarQuit`, `CaptureHelperLifecycle`) with real work in flight: a held screen
// read through `CaptureSession` and `DownloadsCaptureFilePort` into a test folder, a held thumbnail save through
// `CaptureThumbnailController`, a held Recognise Table handoff. The runner is #1290's (`issue1290RunChild`).

// MARK: - The child process

private let issue1290Fix1Start = ContinuousClock.now

private func issue1290Fix1Event(_ name: String) {
    let elapsed = ContinuousClock.now - issue1290Fix1Start
    let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    FileHandle.standardOutput.write(Data("issue1290-event \(name) \(ms)\n".utf8))
}

enum Issue1290Fix1Case: String, Sendable {
    case outsideQuitWhileScreenReadHeld, switchOffWhileScreenReadHeld, outsideQuitWhileScreenReadNeverEnds
    case outsideQuitWhileThumbnailSaveHeld, menuQuitWhileTableHandoffHeld
    case outsideQuitWorkNeverEndsWithdrawalFinishes, outsideQuitWorkAndWithdrawalNeverEnd
}

/// 64 KiB, so a file cut short would show.
private let issue1290Fix1PNG = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31) })

/// Opened by a timer in the child; a gate never opened holds its work for good.
private actor Issue1290Fix1Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private struct Issue1290Fix1Screen: CaptureScreenPort {
    let gate: Issue1290Fix1Gate
    func captureCurrentDisplayPNG() async throws -> Data {
        issue1290Fix1Event("screen-read-started")
        await gate.wait()
        issue1290Fix1Event("screen-read-ended")
        return issue1290Fix1PNG
    }
    func capturePNG(request: CaptureRequest) async throws -> Data { try await captureCurrentDisplayPNG() }
}

/// The real file port into the test folder; with a gate, the write waits for it first (a held save).
private struct Issue1290Fix1Files: CaptureFilePort {
    let files: DownloadsCaptureFilePort
    let gate: Issue1290Fix1Gate?
    func writeNewPNG(_ data: Data, named: String) async throws -> URL {
        issue1290Fix1Event("save-started")
        await gate?.wait()
        let url = try await files.writeNewPNG(data, named: named)
        issue1290Fix1Event("file-written")
        return url
    }
}

private struct Issue1290Fix1Clipboard: CaptureClipboardPort {
    func writePNG(_ png: Data) async -> Bool {
        issue1290Fix1Event("clipboard-written")
        return true
    }
}

private struct Issue1290Fix1Trash: CaptureTrashPort {
    func moveToTrash(_ url: URL) async throws { issue1290Fix1Event("trashed") }
}

private struct Issue1290Fix1Opener: CaptureOpenPort {
    func openInMado(_ url: URL) async throws { issue1290Fix1Event("opened") }
}

private struct Issue1290Fix1Handoff: CaptureAnnotateHandoffPort {
    func write(_ record: CaptureAnnotateHandoffRecord) {}
    func clear() {}
    func take() -> CaptureAnnotateHandoffRecord? { nil }
}

private actor Issue1290Fix1Switch: CaptureBarPreferencePort {
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) {
        self.enabled = enabled
        issue1290Fix1Event(enabled ? "switch-on" : "switch-off")
    }
}

@MainActor private final class Issue1290Fix1Item: CaptureStatusItemHandle {
    func remove() {}
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { false }
}

@MainActor private final class Issue1290Fix1ChildDelegate: NSObject, NSApplicationDelegate {
    private let scenario: Issue1290Fix1Case
    private let folder: URL
    private let queue = CaptureTextWithdrawalQueue()
    private let termination: CaptureHelperTermination
    private let bar: NSPanel
    private let quitBar: CaptureBarQuit
    private let lifecycle: CaptureHelperLifecycle
    private var collapse: CaptureBarCollapseController!
    private let gate = Issue1290Fix1Gate()
    private var thumbnail: CaptureThumbnailController?
    private var kept: [CaptureAdmission] = []

    init(scenario: Issue1290Fix1Case, folder: URL) {
        self.scenario = scenario
        self.folder = folder
        termination = CaptureHelperTermination.live(app: NSApp, queue: queue)
        bar = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 20),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.alphaValue = 0
        let enabled = scenario != .switchOffWhileScreenReadHeld
        let preferences = Issue1290Fix1Switch(enabled: enabled)
        quitBar = CaptureBarQuit(preferences: preferences, exit: CaptureHelperExit(termination: termination),
                                 announce: { issue1290Fix1Event("announce") })
        lifecycle = CaptureHelperLifecycle(preferences: preferences, exit: CaptureHelperExit(termination: termination))
        super.init()
        // As the helper's start(): Quit from either menu starts the quit at once and quits after the Captures.
        collapse = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290Fix1Item() },
                                                quit: { [quitBar] in Task { await quitBar.quit() } },
                                                quitChosen: { [termination] in termination.begin() },
                                                iconPoll: .milliseconds(1), iconSettle: .zero, iconNeverLeft: {})
        termination.attach(collapse)
        termination.willQuit = { [weak self] in
            self?.collapse.quitStarted()
            self?.thumbnail?.close()
            issue1290Fix1Event("will-quit")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        issue1290Fix1Event("launched")
        switch scenario {
        case .outsideQuitWhileScreenReadHeld:
            startCapture()
            later(0.1) { Self.outsideQuit() }
            later(0.6) { [gate] in Self.release(gate) }
            inEveryMode(0.6) { [gate] in Self.release(gate) }
        case .switchOffWhileScreenReadHeld:
            startCapture()
            later(0.1) { [lifecycle] in
                issue1290Fix1Event("switch-changed")
                Task { await lifecycle.switchChanged() }
            }
            // Past the withdrawals' 2-second bound: Turning the bar off waits for the Capture as the menu's Quit does.
            later(2.6) { [gate] in Self.release(gate) }
        case .outsideQuitWhileScreenReadNeverEnds:
            startCapture()
            later(0.1) { Self.outsideQuit() }
        case .outsideQuitWhileThumbnailSaveHeld:
            startThumbnailSave()
            later(0.1) { Self.outsideQuit() }
            later(0.6) { [gate] in Self.release(gate) }
            inEveryMode(0.6) { [gate] in Self.release(gate) }
        case .menuQuitWhileTableHandoffHeld:
            startTableHandoff()
            later(0.1) { [self] in
                issue1290Fix1Event("quit-chosen")
                collapse.perform(.quit)
            }
            later(0.6) { [gate] in Self.release(gate) }
        case .outsideQuitWorkNeverEndsWithdrawalFinishes:
            if let admission = collapse.admitCapture() { kept.append(admission) }
            queue.enqueue {
                usleep(1_000_000)
                issue1290Fix1Event("withdrawn")
            }
            later(0.05) { Self.outsideQuit() }
        case .outsideQuitWorkAndWithdrawalNeverEnd:
            if let admission = collapse.admitCapture() { kept.append(admission) }
            queue.trackWrite(Task.detached { () -> Bool in
                try? await Task.sleep(for: .seconds(3600))
                return true
            })
            later(0.05) { Self.outsideQuit() }
        }
    }

    private static func outsideQuit() {
        issue1290Fix1Event("external-quit")
        NSApp.terminate(nil)
    }

    private static func release(_ gate: Issue1290Fix1Gate) {
        issue1290Fix1Event("released")
        Task { await gate.open() }
    }

    private func session(files gate: Issue1290Fix1Gate?, screen: Issue1290Fix1Gate) -> CaptureSession {
        CaptureSession(screen: Issue1290Fix1Screen(gate: screen),
                       files: Issue1290Fix1Files(files: DownloadsCaptureFilePort(directory: folder), gate: gate),
                       now: { Date(timeIntervalSince1970: 1_800_000_000) }, timeZone: TimeZone(identifier: "UTC"))
    }

    /// As the helper's capture(request:…): admitted first, read, file and clipboard under the admission, then the
    /// thumbnail, which a quit started meanwhile leaves out.
    private func startCapture() {
        guard let admission = collapse.admitCapture() else { return issue1290Fix1Event("refused") }
        let session = session(files: nil, screen: gate)
        Task { [collapse, termination] in
            defer { admission.end() }
            await CaptureHelperWork.showUnlessQuitting(termination, {
                try await collapse!.whileCapturing(admission) {
                    try await session.capture(request: nil, policy: CaptureOutputPolicy(savesToFolder: true,
                                                                                        copiesToClipboard: true),
                                              clipboard: Issue1290Fix1Clipboard())
                }
            }, show: { _ in issue1290Fix1Event("thumbnail-shown") }, failed: { _ in issue1290Fix1Event("status-shown") })
        }
    }

    /// The thumbnail's 存储 on an unsaved Capture, its write held. The thumbnail itself is never put on screen.
    private func startThumbnailSave() {
        let state = CaptureThumbnailState(png: issue1290Fix1PNG, savedURL: nil, clipboard: .notCopied,
                                          folderDisplay: "~/Downloads")
        let model = CaptureThumbnailModel(state: state, session: session(files: gate, screen: Issue1290Fix1Gate()),
                                          clipboard: Issue1290Fix1Clipboard(), trash: Issue1290Fix1Trash())
        let controller = CaptureThumbnailController(model: model, visibleFrame: NSRect(x: -30_000, y: -30_000,
                                                                                        width: 800, height: 600),
                                                    startsTimer: false, decodeImage: { _ in nil },
                                                    opener: Issue1290Fix1Opener(), handoff: Issue1290Fix1Handoff(),
                                                    admit: { [collapse] in collapse?.admitCapture() })
        thumbnail = controller
        (controller.view as? CaptureThumbnailView)?.onAction(.save)
    }

    /// As recogniseTable(request:…): the read, then the request to Mado under the same admission.
    private func startTableHandoff() {
        guard let admission = collapse.admitCapture() else { return issue1290Fix1Event("refused") }
        Task { [collapse, gate] in
            await collapse!.whileCapturing(admission, { issue1290Fix1PNG }, then: { _ in
                issue1290Fix1Event("handoff-started")
                await gate.wait()
                issue1290Fix1Event("handoff-done")
            })
        }
    }

    private func later(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
    }

    /// As `later`, in every common run loop mode: also inside the nested loop of a terminate answered "later", where a
    /// default-mode timer does not fire. Releasing held work is the test's stand-in for ScreenCaptureKit or the disk
    /// finishing, which no run loop mode holds up.
    private func inEveryMode(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
        RunLoop.main.add(timer, forMode: .common)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        termination.shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        issue1290Fix1Event("will-terminate")
    }
}

@_cdecl("mado_issue1290_fix1_child_main") public func issue1290Fix1ChildMain() {
    MainActor.assumeIsolated {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["MADO_1290_CASE"], let scenario = Issue1290Fix1Case(rawValue: name),
              let folder = environment["MADO_1290_FOLDER"] else { exit(70) }
        _ = issue1290Fix1Start
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Issue1290Fix1ChildDelegate(scenario: scenario,
                                                  folder: URL(fileURLWithPath: folder, isDirectory: true))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        issue1290Fix1Event("run-returned")
        exit(0)
    }
}

// MARK: - The parent

private struct Issue1290Fix1Result {
    let run: Issue1290Run
    /// Every name in the test folder after the child ended, hidden ones included.
    let names: [String]
    let files: [String: Data]
}

private func issue1290Fix1Run(_ scenario: Issue1290Fix1Case) async throws -> Issue1290Fix1Result {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290fix1-\(UUID().uuidString)",
                                                                               isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let run = try await issue1290RunChild(named: scenario.rawValue, entry: "mado_issue1290_fix1_child_main",
                                          environment: ["MADO_1290_FOLDER": folder.path])
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    var files: [String: Data] = [:]
    for name in names { files[name] = try Data(contentsOf: folder.appendingPathComponent(name)) }
    return Issue1290Fix1Result(run: run, names: names, files: files)
}

private let issue1290Fix1BoundMs = Int(CaptureHelperTermination.withdrawalBound * 1000)

// MARK: - A Capture in flight when the quit starts

// F1: a quit from outside while the screen read is held waits for the Capture: its file and clipboard are written
// whole, then the helper ends; the thumbnail it would have shown does not appear.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1OutsideQuitFinishesTheCaptureInFlight() async throws {
    let result = try await issue1290Fix1Run(.outsideQuitWhileScreenReadHeld)
    let run = result.run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("will-quit", "released"), "the quit must start while the screen read is held")
    #expect(run.before("file-written", "will-terminate"))
    #expect(run.before("clipboard-written", "will-terminate"))
    #expect(run.count("thumbnail-shown") == 0)
    #expect(run.count("status-shown") == 0)
    #expect(result.names == ["mado-20270115080000.png"])
    #expect(result.files["mado-20270115080000.png"] == issue1290Fix1PNG)
}

// F1: turning the bar off in Settings waits for the Capture as the menu's Quit does, past the withdrawals' bound.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1SwitchOffFinishesTheCaptureInFlight() async throws {
    let result = try await issue1290Fix1Run(.switchOffWhileScreenReadHeld)
    let run = result.run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("will-quit", "released"))
    #expect(run.before("file-written", "will-terminate"))
    #expect(run.before("clipboard-written", "will-terminate"))
    #expect(run.count("thumbnail-shown") == 0)
    let started = try #require(run.time("will-quit"))
    let ended = try #require(run.time("will-terminate"))
    #expect(ended - started >= 2_500 - 150, "the switch's quit must wait for the Capture, not only for the bound")
    #expect(result.names == ["mado-20270115080000.png"])
    #expect(result.files["mado-20270115080000.png"] == issue1290Fix1PNG)
}

// F1: a screen read that never ends holds a quit from outside for the bound, then the process ends; nothing was
// written, nothing shown.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1OutsideQuitEndsAfterTheBoundWhenTheCaptureNeverEnds() async throws {
    let result = try await issue1290Fix1Run(.outsideQuitWhileScreenReadNeverEnds)
    let run = result.run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    let started = try #require(run.time("will-quit"))
    let ended = try #require(run.time("will-terminate"))
    #expect(ended - started >= issue1290Fix1BoundMs - 100)
    #expect(run.count("file-written") == 0)
    #expect(run.count("thumbnail-shown") == 0)
    #expect(run.count("status-shown") == 0)
    #expect(result.names.isEmpty)
}

// F1: a save the user started from the thumbnail before the quit is finished before the process ends.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1OutsideQuitFinishesAThumbnailSave() async throws {
    let result = try await issue1290Fix1Run(.outsideQuitWhileThumbnailSaveHeld)
    let run = result.run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("save-started", "will-quit"))
    #expect(run.before("will-quit", "released"))
    #expect(run.before("file-written", "will-terminate"))
    #expect(result.names == ["mado-20270115080000.png"])
    #expect(result.files["mado-20270115080000.png"] == issue1290Fix1PNG)
}

// F1: the menu's Quit while a Recognise Table handoff is held: the bar goes at once, the handoff ends, then the switch
// goes off and the helper ends.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1MenuQuitHidesAtOnceAndFinishesTheTableHandoff() async throws {
    let run = try await issue1290Fix1Run(.menuQuitWhileTableHandoffHeld).run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("handoff-started", "quit-chosen"))
    #expect(run.before("quit-chosen", "will-quit"))
    #expect(run.before("will-quit", "handoff-done"), "the bar must go when Quit is chosen, not after the handoff")
    #expect(run.before("handoff-done", "switch-off"))
    #expect(run.before("switch-off", "will-terminate"))
    #expect(run.count("will-quit") == 1)
}

// F1: a quit from outside waits for admitted work and withdrawals together, inside one bound.
@Test(.timeLimit(.minutes(1))) func issue1290Fix1OutsideQuitWaitsForWorkAndWithdrawals() async throws {
    let run = try await issue1290Fix1Run(.outsideQuitWorkNeverEndsWithdrawalFinishes).run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("withdrawn", "will-terminate"))
    let started = try #require(run.time("will-quit"))
    let ended = try #require(run.time("will-terminate"))
    #expect(ended - started >= issue1290Fix1BoundMs - 100, "admitted work that never ends holds the quit for the bound")
}

// One bound for both, not one after the other: an upper limit of twice the bound less 300 ms, chosen to tell the two
// apart (a sequential wait takes 4 s).
@Test(.timeLimit(.minutes(1))) func issue1290Fix1OutsideQuitBoundsWorkAndWithdrawalsTogether() async throws {
    let run = try await issue1290Fix1Run(.outsideQuitWorkAndWithdrawalNeverEnd).run
    #expect(!run.hung)
    #expect(run.quitCleanly)
    let started = try #require(run.time("will-quit"))
    let ended = try #require(run.time("will-terminate"))
    #expect(ended - started >= issue1290Fix1BoundMs - 100)
    #expect(ended - started < 2 * issue1290Fix1BoundMs - 300)
}

// MARK: - In process: nothing comes back while quitting

@MainActor private final class Issue1290Fix1CountingItem: CaptureStatusItemHandle {
    var removed = 0
    func remove() { removed += 1 }
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { false }
}

@MainActor private func issue1290Fix1Panel() -> NSPanel {
    let bar = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 20),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    bar.alphaValue = 0
    return bar
}

// M2: while quitting the show / collapse shortcut, Show Capture Bar and Collapse do nothing and save no state.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1WhileQuittingTheBarCannotComeBack() throws {
    let bar = issue1290Fix1Panel()
    defer { bar.orderOut(nil) }
    var items: [Issue1290Fix1CountingItem] = []
    var changes: [Bool] = []
    let collapse = CaptureBarCollapseController(bar: bar, localize: { $0 }, makeStatusItem: { _, _, _, _ in
        let item = Issue1290Fix1CountingItem()
        items.append(item)
        return item
    }, changed: { changes.append($0) }, iconNeverLeft: {})
    collapse.collapse()
    #expect(items.count == 1)
    collapse.quitStarted()
    collapse.toggle()
    collapse.toggle()
    collapse.restore()
    collapse.collapse()
    collapse.perform(.show)
    collapse.perform(.collapse)
    #expect(items.count == 1, "no icon comes back")
    #expect(changes == [true], "no collapsed state is saved while quitting")
    #expect(!bar.isVisible)
    #expect(!collapse.isCollapsed)

    bar.orderFrontRegardless()
    let shown = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                             makeStatusItem: { _, _, _, _ in Issue1290Fix1CountingItem() },
                                             changed: { changes.append($0) }, iconNeverLeft: {})
    shown.quitStarted()
    shown.toggle()
    #expect(!shown.isCollapsed)
    #expect(!bar.isVisible)
    #expect(changes == [true])
}

// The menu's Quit starts the quit at once (the bar goes), and still quits only after the admitted Capture ends.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1QuitChosenStartsTheQuitBeforeTheCaptureEnds() throws {
    let bar = issue1290Fix1Panel()
    defer { bar.orderOut(nil) }
    var chosen = 0
    var quits = 0
    let collapse = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290Fix1CountingItem() },
                                                quit: { quits += 1 }, quitChosen: { chosen += 1 }, iconNeverLeft: {})
    let admission = try #require(collapse.admitCapture())
    collapse.perform(.quit)
    #expect(chosen == 1)
    #expect(quits == 0)
    collapse.perform(.quit)
    #expect(chosen == 1, "a second Quit changes nothing")
    admission.end()
    #expect(quits == 1)
}

@MainActor private final class Issue1290Fix1Flag {
    var value = false
}

// The shared wait: it returns once every admitted Capture has ended, and at once with none.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1WhenIdleWaitsForEveryAdmittedCapture() async throws {
    let bar = issue1290Fix1Panel()
    defer { bar.orderOut(nil) }
    let collapse = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290Fix1CountingItem() },
                                                iconNeverLeft: {})
    await collapse.whenIdle()
    let first = try #require(collapse.admitCapture())
    let second = try #require(collapse.admitCapture())
    let idle = Issue1290Fix1Flag()
    let waiter = Task { @MainActor in
        await collapse.whenIdle()
        idle.value = true
    }
    for _ in 0..<20 { await Task.yield() }
    first.end()
    for _ in 0..<20 { await Task.yield() }
    #expect(!idle.value, "one Capture is still admitted")
    second.end()
    await waiter.value
    #expect(idle.value)
}

private struct Issue1290Fix1Failure: Error {}

// M1 and the rule for every await that shows something: a result that arrives after the quit started shows nothing,
// a failure no status line; without a quit both show.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1AResultAfterTheQuitStartedShowsNothing() async throws {
    let termination = CaptureHelperTermination(app: .shared, drain: {})
    var started = 0
    termination.willQuit = { started += 1 }
    var shown: [Int] = []
    var failed = 0
    await CaptureHelperWork.showUnlessQuitting(termination, { 1 }, show: { shown.append($0) }, failed: { _ in failed += 1 })
    await CaptureHelperWork.showUnlessQuitting(termination, { () async throws -> Int in throw Issue1290Fix1Failure() },
                                               show: { shown.append($0) }, failed: { _ in failed += 1 })
    #expect(shown == [1])
    #expect(failed == 1)
    #expect(!termination.isQuitting)

    let gate = Issue1290Fix1Gate()
    let crossing = Task { @MainActor in
        await CaptureHelperWork.showUnlessQuitting(termination, { () async -> Int in
            await gate.wait()
            return 2
        }, show: { shown.append($0) }, failed: { _ in failed += 1 })
    }
    let failing = Task { @MainActor in
        await CaptureHelperWork.showUnlessQuitting(termination, { () async throws -> Int in
            await gate.wait()
            throw Issue1290Fix1Failure()
        }, show: { shown.append($0) }, failed: { _ in failed += 1 })
    }
    for _ in 0..<20 { await Task.yield() }
    // `begin()` starts the quit without ending this process: it only tells `willQuit`.
    termination.begin()
    termination.begin()
    #expect(termination.isQuitting)
    #expect(started == 1)
    await gate.open()
    await crossing.value
    await failing.value
    #expect(shown == [1], "a window list or a Capture that arrives after the quit started shows nothing")
    #expect(failed == 1, "and no failure shows")
}

// MARK: - Turning the bar on while the old helper quits (F2), on the process port

@MainActor private final class Issue1290Fix1Processes {
    var running: Set<Int32>
    var sleeps: [Duration] = []
    var opens = 0
    /// After this many sleeps the quitting helper is gone; nil: it never goes.
    var goneAfter: Int?
    let leaving: Set<Int32>
    init(running: Set<Int32>, goneAfter: Int?) {
        self.running = running
        leaving = running
        self.goneAfter = goneAfter
    }

    func port(helper: URL) -> WorkspaceCaptureBarProcess {
        WorkspaceCaptureBarProcess(helperURL: helper, isRunning: { [unowned self] in !running.isEmpty },
                                   open: { [unowned self] _ in
                                       opens += 1
                                       running.insert(100 + Int32(opens))
                                   },
                                   running: { [unowned self] in running },
                                   sleep: { [unowned self] duration in
                                       sleeps.append(duration)
                                       if let goneAfter, sleeps.count >= goneAfter { running.subtract(leaving) }
                                   })
    }
}

private actor Issue1290Fix1Preferences: CaptureBarPreferencePort {
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) { self.enabled = enabled }
}

private func issue1290Fix1Helper() throws -> URL {
    let helper = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290fix1-\(UUID().uuidString).app")
    try FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
    return helper
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1ProcessPortListsTheRunningHelpers() throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [7, 9], goneAfter: nil)
    #expect(processes.port(helper: helper).runningCaptureBars() == [7, 9])
}

// The wait polls without blocking until the quitting helper is gone; a helper started meanwhile does not hold it.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1ProcessPortWaitsUntilTheQuittingHelperIsGone() async throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [7], goneAfter: 3)
    let port = processes.port(helper: helper)
    processes.running.insert(8)
    #expect(await port.waitUntilGone([7]))
    #expect(processes.sleeps.count == 3)
    #expect(processes.sleeps.allSatisfy { $0 == WorkspaceCaptureBarProcess.gonePoll })
    #expect(processes.running == [8])

    let idle = Issue1290Fix1Processes(running: [], goneAfter: nil)
    #expect(await idle.port(helper: helper).waitUntilGone([]))
    #expect(idle.sleeps.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1ProcessPortGivesUpAfterTheBound() async throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [7], goneAfter: nil)
    #expect(!(await processes.port(helper: helper).waitUntilGone([7])))
    #expect(processes.sleeps.count == WorkspaceCaptureBarProcess.gonePolls)
}

// F2, the old helper gone only after the start looked: the start waits, then launches one bar.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1TurningOnWhileTheOldHelperQuitsLaunchesOneBar() async throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [7], goneAfter: 2)
    let preferences = Issue1290Fix1Preferences(enabled: false)
    let control = CaptureBarControl(preferences: preferences, process: processes.port(helper: helper))
    try await control.setEnabled(true)
    #expect(processes.opens == 1)
    #expect(processes.running == [101], "exactly one bar runs: the new one")
    #expect(await preferences.isCaptureBarEnabled())
}

// F2, the old helper already gone: one launch, no wait.
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1TurningOnAfterTheOldHelperLeftLaunchesOneBar() async throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [], goneAfter: nil)
    let preferences = Issue1290Fix1Preferences(enabled: false)
    let control = CaptureBarControl(preferences: preferences, process: processes.port(helper: helper))
    try await control.setEnabled(true)
    #expect(processes.opens == 1)
    #expect(processes.sleeps.isEmpty)
    #expect(await preferences.isCaptureBarEnabled())
}

// F2: an old helper that does not go leaves no switch on without a bar; Settings shows its failure (the switch off).
@MainActor @Test(.timeLimit(.minutes(1))) func issue1290Fix1TurningOnWhenTheOldHelperStaysTurnsTheSwitchOff() async throws {
    let helper = try issue1290Fix1Helper()
    defer { try? FileManager.default.removeItem(at: helper) }
    let processes = Issue1290Fix1Processes(running: [7], goneAfter: nil)
    let preferences = Issue1290Fix1Preferences(enabled: false)
    let control = CaptureBarControl(preferences: preferences, process: processes.port(helper: helper))
    await #expect(throws: CaptureBarControlError.previousHelperStillRunning) { try await control.setEnabled(true) }
    #expect(processes.opens == 0)
    #expect(!(await preferences.isCaptureBarEnabled()))
}
