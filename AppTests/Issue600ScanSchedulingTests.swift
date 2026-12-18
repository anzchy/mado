import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoInfrastructure
import MadoMacUI

@MainActor private final class Motion600S: ReduceMotionSource {
    var reduceMotion = false
    var onChange: (@MainActor () -> Void)?
}

/// One fresh controller over real system access, as in #507, with every lifecycle event and its time since the open.
@MainActor private final class Sched600Rig {
    let start = ContinuousClock.now
    let controller: CanvasWindowController
    let window: NSWindow
    var events: [(String, ContinuousClock.Instant)] = []
    /// Called on the main actor inside the observer, right after each event is recorded.
    var onEvent: (String) -> Void = { _ in }

    init(base: URL, index: Int) throws {
        _ = NSApplication.shared
        let system = SystemSecurityScope()
        let access = try FileAccess(scope: system, bookmarks: system,
            store: BookmarkStore(url: base.appendingPathComponent("roots-\(index).json")), buildSHA: "issue600-sched")
        let services = AccessServices(files: access,
            recent: RecentFolderStore(url: base.appendingPathComponent("recent-\(index).json")),
            browser: FolderBrowser(), watch: WatchHub(access: access, source: FSEventSource(), scheduler: DispatchWatchScheduler()))
        controller = CanvasWindowController(pipeline: ImageIOPipeline(), preferencesStore: InMemoryDisplayPreferencesStore(),
            accessServices: Task { services }, motionPolicy: MotionPolicy(source: Motion600S()))
        window = try #require(controller.window)
        controller.folderOpenLifecycleObserver = { [weak self] event in
            self?.events.append((event.description, .now))
            self?.onEvent(event.description)
        }
    }
    func at(_ name: String) -> ContinuousClock.Instant? { events.first { $0.0.hasSuffix(name) && $0.0.hasPrefix("scan#") || $0.0 == name }?.1 }
    func index(_ name: String) -> Int? { events.firstIndex { $0.0 == name } }
    var names: [String] { events.map(\.0) }
    var scanComplete: Bool {
        controller.session.folderScan?.sourceSnapshot?.isComplete == true && controller.session.folderScan?.isScanning == false
    }
    func ms(_ from: ContinuousClock.Instant?, _ to: ContinuousClock.Instant?) -> String {
        guard let from, let to else { return "none" }
        return "\(ActiveTimeWait.Report.ms(from.duration(to: to)))ms"
    }
    func close() { onEvent = { _ in }; window.close() }
}

private func fixture600S() throws -> (base: URL, actual: URL, symlink: URL) {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("sched600-\(UUID())")
    let actual = base.appendingPathComponent("actual"), symlink = base.appendingPathComponent("symlink")
    try fm.createDirectory(at: actual, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: symlink, withDestinationURL: actual)
    let asset = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestAssets/synthetic/landscape-3x2.png")
    let data = try Data(contentsOf: asset)
    for index in 0..<3 { try data.write(to: actual.appendingPathComponent("\(index).png")) }
    return (base, actual, symlink)
}

/// Polls with a 5 ms pause and nothing else until `condition` holds or `cap` of wall time has passed.
@MainActor private func wallWait(cap: Duration, between: () -> Void = {}, _ condition: () -> Bool) async throws -> Bool {
    let end = ContinuousClock.now.advanced(by: cap)
    while !condition() {
        if ContinuousClock.now >= end { return false }
        between()
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// AC-2: the scan task's first instruction is reported before it builds its presentation authority and reports
/// `started`, so "created but never entered" and "entered, then slow" read apart.
@Test(.timeLimit(.minutes(2))) @MainActor
func issue600ScanTaskReportsEnteredBeforeStarted() async throws {
    let fixture = try fixture600S()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let rig = try Sched600Rig(base: fixture.base, index: 0)
    defer { rig.close() }
    rig.controller.openGrantedFolder(fixture.actual)
    let done = try await wallWait(cap: .seconds(20)) { rig.scanComplete && rig.names.contains("scan#2 completed") }
    #expect(done, "events: \(rig.names)")
    let entered = try #require(rig.index("scan#2 entered"), "events: \(rig.names)")
    let started = try #require(rig.index("scan#2 started"), "events: \(rig.names)")
    #expect(entered < started, "events: \(rig.names)")
    #expect(rig.names.filter { $0 == "scan#2 entered" }.count == 1, "events: \(rig.names)")
    #expect(!rig.names.contains("grant#1 entered"), "only the scan task reports entered: \(rig.names)")
}

/// AC-4 evidence (#600, #1142): main-actor time from openFolder's return (`grant#1 completed`) to the scan task's
/// first instruction, for each input on a fresh controller, with and without `window.update()` right after the open
/// and between polls. It asserts only that the scan starts and completes within the wall cap; the times are printed.
@Test(.timeLimit(.minutes(3)), arguments: [false, true]) @MainActor
func issue600ScanTaskSchedulingAfterOpen(update: Bool) async throws {
    let fixture = try fixture600S()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    var inputs: [(String, URL)] = [("direct", fixture.actual), ("symlink", fixture.symlink),
        ("symlink (directory URL)", fixture.base.appendingPathComponent("symlink", isDirectory: true))]
    do {
        let alias = fixture.base.appendingPathComponent("Finder alias")
        let bookmark = try fixture.actual.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        inputs.append(("Finder alias (chooser-resolved)", try URL(resolvingAliasFileAt: alias, options: [.withoutUI, .withoutMounting])))
    } catch {
        print("[i600-sched] Finder alias fixture unavailable: \(error)")
    }
    // Two waits per input share its part of the 3-minute limit.
    let cap = Duration.seconds(180) / (inputs.count + 1) / 2
    for (index, input) in inputs.enumerated() {
        let rig = try Sched600Rig(base: fixture.base, index: index)
        defer { rig.close() }
        var updateCall: Duration?
        var pollUpdates = Duration.zero, slowestPollUpdate = Duration.zero
        rig.onEvent = { event in
            // grant#1 completed is reported right after openFolder returns, still in the same main-actor turn.
            guard update, event == "grant#1 completed" else { return }
            let before = ContinuousClock.now
            rig.window.update()
            updateCall = before.duration(to: .now)
        }
        rig.controller.openGrantedFolder(input.1)
        // Main-actor time, not wall time: the real heartbeat names process-wide stalls apart (review M5). The budget is
        // the wall cap, so only the cap can end it; this test sets no new threshold.
        var wait = ActiveTimeWait()
        wait.budget = cap
        wait.wallCap = cap
        let report = try await wait.until(between: {
            guard update else { return }
            let before = ContinuousClock.now
            rig.window.update()
            let spent = before.duration(to: .now)
            pollUpdates += spent; slowestPollUpdate = max(slowestPollUpdate, spent)
        }) { rig.at("entered") != nil }
        let entered = report.held
        let complete = try await wallWait(cap: cap) { rig.scanComplete }
        let opened = rig.at("grant#1 completed"), enteredAt = rig.at("entered"), startedAt = rig.at("started")
        let line = "\(input.0) update=\(update): openToEntered=\(rig.ms(opened, enteredAt)) " +
            "enteredToStarted=\(rig.ms(enteredAt, startedAt)) updateCall=\(updateCall.map { "\(ActiveTimeWait.Report.ms($0))ms" } ?? "none") " +
            "pollUpdates=\(ActiveTimeWait.Report.ms(pollUpdates))ms slowestPollUpdate=\(ActiveTimeWait.Report.ms(slowestPollUpdate))ms " +
            "complete=\(complete) wait \(report) events [\(rig.events.map { "+\(ActiveTimeWait.Report.ms(rig.start.duration(to: $0.1)))ms \($0.0)" }.joined(separator: ", "))]"
        print("[i600-sched] \(line)")
        #expect(entered, "the scan task never entered within the wall cap: \(line)")
        #expect(complete, "the scan did not complete within the wall cap: \(line)")
    }
}

/// #600, owner option A (2026-12-18): through the real open path, the title-bar proxy (`representedURL`) of a folder
/// window is the real folder and the title is the name the user opened — right after `openFolder` returns and after
/// the first scan completes. Direct passes before and after the fix; the two symlink kinds name themselves when not.
@Test(.timeLimit(.minutes(2)), arguments: ["direct", "symlink", "symlink (directory URL)"]) @MainActor
func issue600FolderProxyPointsToTheRealFolder(kind: String) async throws {
    let fixture = try fixture600S()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let input: URL, title: String
    switch kind {
    case "direct": input = fixture.actual; title = "actual"
    case "symlink": input = fixture.symlink; title = "symlink"
    default: input = fixture.base.appendingPathComponent("symlink", isDirectory: true); title = "symlink"
    }
    let rig = try Sched600Rig(base: fixture.base, index: 0)
    defer { rig.close() }
    var atOpen: (proxy: String?, title: String)?
    rig.onEvent = { event in
        // Reported right after openFolder returns, in the same main-actor turn.
        guard event == "grant#1 completed" else { return }
        atOpen = (rig.window.representedURL?.standardizedFileURL.path, rig.window.title)
    }
    rig.controller.openGrantedFolder(input)
    // Generous cap for the scan to finish; the assertions below do not depend on how long it took.
    let done = try await wallWait(cap: .seconds(20)) { rig.scanComplete && rig.names.contains("scan#2 completed") }
    #expect(done, "\(kind): scan did not complete: \(rig.names)")
    let opened = try #require(atOpen, "\(kind): no grant#1 completed: \(rig.names)")
    #expect(opened.proxy == fixture.actual.path, "\(kind) at open: proxy \(opened.proxy ?? "nil") is not the real folder")
    #expect(opened.title == title, "\(kind) at open: title \(opened.title)")
    let proxy = rig.window.representedURL?.standardizedFileURL.path
    #expect(proxy == fixture.actual.path, "\(kind) after scan: proxy \(proxy ?? "nil") is not the real folder")
    #expect(rig.window.title == title, "\(kind) after scan: title \(rig.window.title)")
}
