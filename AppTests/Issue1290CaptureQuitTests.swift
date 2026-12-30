import AppKit
import Darwin
import Testing
import MadoApplication

// #1290: the Capture Bar helper hung on Quit. Its quits start inside main-actor tasks; `applicationShouldTerminate`
// answered "later" and replied from another main-actor task, which the nested run loop inside `terminate` never runs.
// Each case below runs the helper's real quit logic (`CaptureHelperTermination`, `CaptureHelperExit`, `CaptureBarQuit`,
// `CaptureHelperLifecycle`, `CaptureBarCollapseController`, `CaptureHelperStartup`, `CaptureTextQuitDrain`) in a real
// `NSApplication` in a child process. The child loads this test bundle; a hang ends it after `issue1290HangBound`.

// MARK: - The child process

private let issue1290Start = ContinuousClock.now

/// One line per event, written unbuffered so a child ended after the hang bound still leaves its events.
private func issue1290Event(_ name: String) {
    let elapsed = ContinuousClock.now - issue1290Start
    let ms = elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    FileHandle.standardOutput.write(Data("issue1290-event \(name) \(ms)\n".utf8))
}

enum Issue1290Case: String, CaseIterable, Sendable {
    case menuNothingPending, menuPendingFinishes, menuPendingNeverFinishes
    case switchOffNothingPending, switchOffPendingFinishes
    case launchExit
    case externalNothingPending, externalPendingFinishes, externalFromMainActorTask, externalFromMainQueue
    case secondQuitWhileWaiting, externalWhileWaiting
    case quitWhileCaptureAdmitted
}

private actor Issue1290Switch: CaptureBarPreferencePort {
    private var enabled: Bool
    init(enabled: Bool) { self.enabled = enabled }
    func isCaptureBarEnabled() -> Bool { enabled }
    func setCaptureBarEnabled(_ enabled: Bool) {
        self.enabled = enabled
        issue1290Event(enabled ? "switch-on" : "switch-off")
    }
}

@MainActor private final class Issue1290Item: CaptureStatusItemHandle {
    func remove() { issue1290Event("icon-removed") }
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { true }
}

@MainActor private final class Issue1290HeldLock: CaptureHelperInstanceLockPort {
    func claim() -> CaptureHelperInstanceClaim { .heldElsewhere }
}

@MainActor private final class Issue1290ChildDelegate: NSObject, NSApplicationDelegate {
    private let scenario: Issue1290Case
    private let queue = CaptureTextWithdrawalQueue()
    private let termination: CaptureHelperTermination
    private let bar: NSPanel
    private let quitBar: CaptureBarQuit
    private let lifecycle: CaptureHelperLifecycle
    private var collapse: CaptureBarCollapseController!
    private var admission: CaptureAdmission?

    init(scenario: Issue1290Case) {
        self.scenario = scenario
        termination = CaptureHelperTermination.live(app: NSApp, queue: queue)
        // Far off every screen and fully transparent: the child shows nothing.
        bar = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 20),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.alphaValue = 0
        let enabled = scenario != .switchOffNothingPending && scenario != .switchOffPendingFinishes
        quitBar = CaptureBarQuit(preferences: Issue1290Switch(enabled: enabled),
                                 exit: CaptureHelperExit(termination: termination),
                                 announce: { issue1290Event("announce") })
        lifecycle = CaptureHelperLifecycle(preferences: Issue1290Switch(enabled: enabled),
                                           exit: CaptureHelperExit(termination: termination))
        super.init()
        // As the helper's start(): the bar menu's and the icon menu's Quit reach CaptureBarQuit from a task.
        collapse = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290Item() },
                                                quit: { [quitBar] in Task { await quitBar.quit() } },
                                                quitChosen: { [termination] in termination.begin() },
                                                iconPoll: .milliseconds(1), iconSettle: .zero, iconNeverLeft: {})
        termination.attach(collapse)
        termination.willQuit = { [bar, collapse] in
            collapse?.quitStarted()
            issue1290Event("will-quit")
            issue1290Event(bar.isVisible ? "bar-visible" : "bar-hidden")
            issue1290Event(collapse?.acceptsCaptures == true ? "admits-captures" : "refuses-captures")
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        issue1290Event("launched")
        bar.orderFrontRegardless()
        if bar.isVisible { issue1290Event("bar-shown") }
        switch scenario {
        case .launchExit:
            // As the helper: another copy holds the lock, so this launch exits before any bar.
            CaptureHelperStartup.launch(lock: Issue1290HeldLock(), barEnabled: { true },
                                        exit: { [termination] in termination.quit() }, start: {})
        case .menuPendingFinishes, .switchOffPendingFinishes, .externalPendingFinishes, .secondQuitWhileWaiting,
             .externalWhileWaiting:
            pendingWithdrawal(finishesAfter: 0.4)
            later(0.05) { [self] in firstQuit() }
        case .menuPendingNeverFinishes:
            pendingWithdrawalThatNeverFinishes()
            later(0.05) { [self] in firstQuit() }
        case .quitWhileCaptureAdmitted:
            admission = collapse.admitCapture()
            later(0.05) { [self] in
                issue1290Event("quit-chosen")
                collapse.perform(.quit)
            }
            later(0.45) { [self] in
                issue1290Event("capture-ended")
                admission?.end()
            }
        default:
            later(0.05) { [self] in firstQuit() }
        }
        switch scenario {
        case .secondQuitWhileWaiting:
            later(0.2) { [self] in
                issue1290Event("second-quit")
                collapse.perform(.quit)
                Task { await quitBar.quit() }
                Task { await lifecycle.switchChanged() }
                termination.quit()
            }
        case .externalWhileWaiting:
            later(0.2) {
                issue1290Event("external-quit")
                NSApp.terminate(nil)
            }
        default: break
        }
    }

    private func firstQuit() {
        switch scenario {
        case .menuNothingPending, .menuPendingFinishes, .menuPendingNeverFinishes, .secondQuitWhileWaiting,
             .externalWhileWaiting:
            issue1290Event("quit-chosen")
            collapse.perform(.quit)
        case .switchOffNothingPending, .switchOffPendingFinishes:
            // As the helper's stopIfSwitchOff(), told by Settings' switch.
            issue1290Event("switch-changed")
            Task { await lifecycle.switchChanged() }
        case .externalNothingPending, .externalPendingFinishes:
            issue1290Event("external-quit")
            NSApp.terminate(nil)
        case .externalFromMainActorTask:
            issue1290Event("external-quit")
            Task { @MainActor in NSApp.terminate(nil) }
        case .externalFromMainQueue:
            issue1290Event("external-quit")
            DispatchQueue.main.async { NSApp.terminate(nil) }
        case .launchExit, .quitWhileCaptureAdmitted: break
        }
    }

    private func pendingWithdrawal(finishesAfter seconds: Double) {
        queue.enqueue {
            usleep(useconds_t(seconds * 1_000_000))
            issue1290Event("withdrawn")
        }
    }

    private func pendingWithdrawalThatNeverFinishes() {
        queue.trackWrite(Task.detached { () -> Bool in
            try? await Task.sleep(for: .seconds(3600))
            return true
        })
    }

    private func later(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = termination.shouldTerminate()
        issue1290Event(reply == .terminateNow ? "should-terminate-now" : reply == .terminateLater
                       ? "should-terminate-later" : "should-terminate-cancel")
        return reply
    }

    func applicationWillTerminate(_ notification: Notification) {
        issue1290Event("will-terminate")
    }
}

/// The child's entry, found by the small native runner with `dlsym`. It runs on the process's plain main thread, as
/// the helper's `main()` does.
@_cdecl("mado_issue1290_child_main") public func issue1290ChildMain() {
    MainActor.assumeIsolated {
        guard let name = ProcessInfo.processInfo.environment["MADO_1290_CASE"],
              let scenario = Issue1290Case(rawValue: name) else { exit(70) }
        _ = issue1290Start
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = Issue1290ChildDelegate(scenario: scenario)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        issue1290Event("run-returned")
        exit(0)
    }
}

// MARK: - The parent

/// Generous: a quit that ends takes the 2-second bound at most, plus process start and exit.
private let issue1290HangBound: Duration = .seconds(20)

private final class Issue1290BundleAnchor: NSObject {}

private struct Issue1290Failure: Error, CustomStringConvertible {
    let description: String
}

struct Issue1290Run: Sendable {
    let status: Int32
    let exited: Bool
    let hung: Bool
    let events: [(name: String, ms: Int)]
    let output: String

    func names() -> [String] { events.map(\.name) }
    func count(_ name: String) -> Int { events.filter { $0.name == name }.count }
    func time(_ name: String) -> Int? { events.first { $0.name == name }?.ms }
    func before(_ first: String, _ second: String) -> Bool {
        guard let a = names().firstIndex(of: first), let b = names().firstIndex(of: second) else { return false }
        return a < b
    }
    /// Ended by itself through AppKit's terminate, status 0, within the hang bound.
    var quitCleanly: Bool { !hung && exited && status == 0 && count("will-terminate") == 1 }
}

/// Builds the native runner once per test process.
private actor Issue1290Runner {
    static let shared = Issue1290Runner()
    private var built: Task<URL, Error>?

    func executable() async throws -> URL {
        if let built { return try await built.value }
        let task = Task { try await Self.build() }
        built = task
        return try await task.value
    }

    private static func build() async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("runner.c")
        let executable = folder.appendingPathComponent("runner")
        try #"""
        #include <dlfcn.h>
        #include <stdio.h>
        #include <stdlib.h>
        int main(void) {
            const char *path = getenv("MADO_1290_TEST_BINARY");
            if (!path) return 70;
            void *handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
            if (!handle) { fprintf(stderr, "issue1290 dlopen: %s\n", dlerror()); return 70; }
            const char *symbol = getenv("MADO_1290_ENTRY");
            void (*entry)(void) = (void (*)(void))dlsym(handle, symbol ? symbol : "mado_issue1290_child_main");
            if (!entry) { fprintf(stderr, "issue1290 dlsym: %s\n", dlerror()); return 71; }
            entry();
            return 72;
        }
        """#.write(to: source, atomically: true, encoding: .utf8)
        let selection = try await run(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], in: folder, name: "select")
        let developer = URL(fileURLWithPath: selection.output.trimmingCharacters(in: .whitespacesAndNewlines))
            .appendingPathComponent("Platforms/MacOSX.platform/Developer")
        let products = Bundle(for: Issue1290BundleAnchor.self).bundleURL.deletingLastPathComponent()
        var arguments = ["clang", "-o", executable.path, source.path]
        for path in [developer.appendingPathComponent("Library/Frameworks").path,
                     developer.appendingPathComponent("usr/lib").path, products.path,
                     products.appendingPathComponent("PackageFrameworks").path] {
            arguments += ["-Wl,-rpath,\(path)"]
        }
        let build = try await run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments, in: folder, name: "build")
        guard build.status == 0 else { throw Issue1290Failure(description: "runner build failed: \(build.output)") }
        return executable
    }

    private static func run(_ tool: URL, _ arguments: [String], in folder: URL,
                            name: String) async throws -> (status: Int32, output: String) {
        let log = folder.appendingPathComponent("\(name).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        let deadline = ContinuousClock.now + .seconds(60)
        while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        if process.isRunning {
            try await issue1290End(process)
            throw Issue1290Failure(description: "\(name) did not finish in 60 s")
        }
        return (process.terminationStatus, (try? String(contentsOf: log, encoding: .utf8)) ?? "")
    }
}

/// Ends a child and waits until Foundation has seen it go. Polls rather than `waitUntilExit()`, which spins the calling
/// thread's run loop and on a cooperative thread did not return after the child was killed.
private func issue1290End(_ process: Process) async throws {
    process.terminate()
    kill(process.processIdentifier, SIGKILL)
    let deadline = ContinuousClock.now + .seconds(10)
    while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    if process.isRunning { throw Issue1290Failure(description: "child \(process.processIdentifier) did not end after SIGKILL") }
}

/// Runs one case in its own process. A child still running after the hang bound is ended here and reported as hung.
func issue1290RunChild(_ scenario: Issue1290Case) async throws -> Issue1290Run {
    try await issue1290RunChild(named: scenario.rawValue, entry: "mado_issue1290_child_main")
}

/// As above for any child entry (#1290 fix1): `entry` is the `@_cdecl` name, `environment` is added to the child's.
func issue1290RunChild(named scenario: String, entry: String,
                       environment extra: [String: String] = [:]) async throws -> Issue1290Run {
    let runner = try await Issue1290Runner.shared.executable()
    let binary = try #require(Bundle(for: Issue1290BundleAnchor.self).executablePath)
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("issue1290-\(scenario)-\(UUID()).log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    let handle = try FileHandle(forWritingTo: log)
    defer { try? handle.close() }
    let process = Process()
    process.executableURL = runner
    var environment = ProcessInfo.processInfo.environment
    environment["MADO_1290_TEST_BINARY"] = binary
    environment["MADO_1290_CASE"] = scenario
    environment["MADO_1290_ENTRY"] = entry
    environment.merge(extra) { _, new in new }
    process.environment = environment
    process.standardOutput = handle
    process.standardError = handle
    try process.run()
    let deadline = ContinuousClock.now + issue1290HangBound
    while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    let hung = process.isRunning
    if hung { try await issue1290End(process) }
    let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    let events = output.split(separator: "\n").compactMap { line -> (name: String, ms: Int)? in
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "issue1290-event", let ms = Int(parts[2]) else { return nil }
        return (String(parts[1]), ms)
    }
    if hung { print("[issue1290] \(scenario) still running after \(issue1290HangBound): ended it; events \(events.map(\.name))") }
    if events.isEmpty { print("[issue1290] \(scenario) output: \(output)") }
    return Issue1290Run(status: process.terminationStatus, exited: process.terminationReason == .exit, hung: hung,
                        events: events, output: output)
}

// MARK: - Quits the helper starts itself

// AC: Quit from the bar's menu and from the menu bar icon's menu (both route `perform(.quit)`) ends the helper, the
// switch off and Settings told first.
@Test(.timeLimit(.minutes(1))) func issue1290MenuQuitWithNothingPendingEndsTheHelper() async throws {
    let run = try await issue1290RunChild(.menuNothingPending)
    #expect(!run.hung, "Quit must end the helper, not hang")
    #expect(run.quitCleanly)
    #expect(run.before("switch-off", "announce"))
    #expect(run.before("announce", "will-terminate"))
    #expect(run.count("will-quit") == 1)
}

// AC: a pending cloud text request is withdrawn before the helper is gone.
@Test(.timeLimit(.minutes(1))) func issue1290MenuQuitWaitsForAPendingWithdrawalThatFinishes() async throws {
    let run = try await issue1290RunChild(.menuPendingFinishes)
    #expect(!run.hung, "Quit must end the helper, not hang")
    #expect(run.quitCleanly)
    #expect(run.before("withdrawn", "will-terminate"))
    #expect(run.count("withdrawn") == 1)
}

// AC: the wait is bounded: a withdrawal that never finishes holds the quit for the 2-second bound, then it ends.
@Test(.timeLimit(.minutes(1))) func issue1290MenuQuitEndsAfterTheBoundWhenAWithdrawalNeverFinishes() async throws {
    let run = try await issue1290RunChild(.menuPendingNeverFinishes)
    #expect(!run.hung, "Quit must end the helper after the bound, not hang")
    #expect(run.quitCleanly)
    #expect(run.count("withdrawn") == 0)
    let started = try #require(run.time("will-quit"))
    let ended = try #require(run.time("will-terminate"))
    // The bound was waited for (a lower limit only; no upper limit on wall time besides the hang bound).
    #expect(ended - started >= Int(CaptureHelperTermination.withdrawalBound * 1000) - 100)
}

// AC: turning the bar off in Settings ends the helper.
@Test(.timeLimit(.minutes(1))) func issue1290SwitchOffWithNothingPendingEndsTheHelper() async throws {
    let run = try await issue1290RunChild(.switchOffNothingPending)
    #expect(!run.hung, "Turning the bar off must end the helper, not hang")
    #expect(run.quitCleanly)
    #expect(run.count("will-quit") == 1)
}

@Test(.timeLimit(.minutes(1))) func issue1290SwitchOffWaitsForAPendingWithdrawalThatFinishes() async throws {
    let run = try await issue1290RunChild(.switchOffPendingFinishes)
    #expect(!run.hung, "Turning the bar off must end the helper, not hang")
    #expect(run.quitCleanly)
    #expect(run.before("withdrawn", "will-terminate"))
}

// A launch that must not run (another copy holds the lock) still exits.
@Test(.timeLimit(.minutes(1))) func issue1290LaunchThatMustNotRunExits() async throws {
    let run = try await issue1290RunChild(.launchExit)
    #expect(!run.hung, "a second copy must exit at launch")
    #expect(run.quitCleanly)
}

// MARK: - Quits from outside

// AC: a quit from outside (log out, the system's Quit) is answered "later" and still waits for the withdrawal.
@Test(.timeLimit(.minutes(1))) func issue1290QuitFromOutsideWithNothingPendingEndsTheHelper() async throws {
    let run = try await issue1290RunChild(.externalNothingPending)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.count("should-terminate-later") == 1)
}

@Test(.timeLimit(.minutes(1))) func issue1290QuitFromOutsideWaitsForAPendingWithdrawal() async throws {
    let run = try await issue1290RunChild(.externalPendingFinishes)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.count("should-terminate-later") == 1)
    #expect(run.before("will-quit", "withdrawn"))
    #expect(run.before("withdrawn", "will-terminate"))
}

// A terminate that some other path calls from inside a main-actor task, or from a main-queue block, is still answered:
// the late reply does not depend on the main queue, which the nested run loop does not drain.
@Test(.timeLimit(.minutes(1))) func issue1290TerminateFromAMainActorTaskIsStillAnswered() async throws {
    let run = try await issue1290RunChild(.externalFromMainActorTask)
    #expect(!run.hung, "a terminate from a main-actor task must not hang")
    #expect(run.quitCleanly)
}

@Test(.timeLimit(.minutes(1))) func issue1290TerminateFromAMainQueueBlockIsStillAnswered() async throws {
    let run = try await issue1290RunChild(.externalFromMainQueue)
    #expect(!run.hung, "a terminate from DispatchQueue.main.async must not hang")
    #expect(run.quitCleanly)
}

// MARK: - Repeated and overlapping quits

// AC: a second quit request while the first waits changes nothing.
@Test(.timeLimit(.minutes(1))) func issue1290SecondQuitWhileWaitingChangesNothing() async throws {
    let run = try await issue1290RunChild(.secondQuitWhileWaiting)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("second-quit", "withdrawn"), "the second quit must arrive while the first waits")
    #expect(run.count("will-quit") == 1)
    #expect(run.count("withdrawn") == 1)
    #expect(run.count("announce") == 1)
    #expect(run.before("withdrawn", "will-terminate"))
}

@Test(.timeLimit(.minutes(1))) func issue1290QuitFromOutsideWhileASelfQuitWaitsStillEnds() async throws {
    let run = try await issue1290RunChild(.externalWhileWaiting)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("external-quit", "withdrawn"), "the outside quit must arrive while the first waits")
    #expect(run.count("will-quit") == 1)
    #expect(run.before("withdrawn", "will-terminate"))
}

// MARK: - Quit while a Capture is admitted; the bar goes at once

// Quit waits for an admitted Capture, then quits; no new Capture is admitted meanwhile. The bar goes when Quit is
// chosen (#1290 fix1), before the Capture ends.
@Test(.timeLimit(.minutes(1))) func issue1290QuitWhileACaptureIsAdmittedRunsAfterItEnds() async throws {
    let run = try await issue1290RunChild(.quitWhileCaptureAdmitted)
    #expect(!run.hung)
    #expect(run.quitCleanly)
    #expect(run.before("quit-chosen", "will-quit"))
    #expect(run.before("will-quit", "capture-ended"))
    #expect(run.before("capture-ended", "will-terminate"))
    #expect(run.before("capture-ended", "switch-off"))
    #expect(run.count("will-quit") == 1)
}

// The bar and its icon go the moment the quit starts, before the wait, and no Capture is admitted from then on.
@Test(.timeLimit(.minutes(1))) func issue1290BarGoesAndCapturesStopWhenTheQuitStarts() async throws {
    let run = try await issue1290RunChild(.menuPendingFinishes)
    #expect(!run.hung)
    #expect(run.before("will-quit", "withdrawn"))
    #expect(run.before("bar-shown", "will-quit"))
    #expect(run.count("bar-hidden") == 1)
    #expect(run.count("bar-visible") == 0)
    #expect(run.count("refuses-captures") == 1)
}

// MARK: - In process

@MainActor private final class Issue1290LoggingItem: CaptureStatusItemHandle {
    var removed = 0
    func remove() { removed += 1 }
    func setHidden(_ hidden: Bool) {}
    var isOnScreen: Bool { true }
}

@MainActor @Test(.timeLimit(.minutes(1))) func issue1290QuitStartedHidesTheBarAndIconAndRefusesCaptures() throws {
    let bar = NSPanel(contentRect: NSRect(x: -30_000, y: -30_000, width: 40, height: 20),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    bar.alphaValue = 0
    defer { bar.orderOut(nil) }
    var items: [Issue1290LoggingItem] = []
    var quits = 0
    let collapse = CaptureBarCollapseController(bar: bar, localize: { $0 }, makeStatusItem: { _, _, _, _ in
        let item = Issue1290LoggingItem()
        items.append(item)
        return item
    }, quit: { quits += 1 }, iconNeverLeft: {})
    collapse.collapse()
    let item = try #require(items.first)
    collapse.quitStarted()
    #expect(item.removed == 1)
    #expect(!collapse.isCollapsed)
    #expect(!collapse.acceptsCaptures)
    #expect(collapse.admitCapture() == nil)
    collapse.perform(.quit)
    #expect(quits == 0, "the quit already under way is not started again")

    bar.orderFrontRegardless()
    let expanded = CaptureBarCollapseController(bar: bar, localize: { $0 },
                                                makeStatusItem: { _, _, _, _ in Issue1290LoggingItem() },
                                                iconNeverLeft: {})
    expanded.quitStarted()
    #expect(!bar.isVisible)
    #expect(expanded.admitCapture() == nil)
}
