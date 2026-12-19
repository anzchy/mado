import Foundation
import Testing

/// i600-instr: a fake clock where both `between` and `pause` take scripted steps. The heartbeat is never silent, so every
/// long gap is main-actor time, as in the hosted #600 failures (stalls=[]).
@MainActor private final class Split600 {
    let base = ContinuousClock.now
    var offset = Duration.zero
    var betweenSteps: [Duration]
    var pauseSteps: [Duration]
    var looks = 0
    /// Heartbeat silence reported for every gap longer than the threshold.
    var silence = Duration.zero
    /// Called from `pause` at the instant each heartbeat tick would land, with the pause's start and end.
    var onPause: (ContinuousClock.Instant, ContinuousClock.Instant) -> Void = { _, _ in }
    init(between: [Duration], pause: [Duration]) { betweenSteps = between; pauseSteps = pause }
    func wait() -> ActiveTimeWait {
        var wait = ActiveTimeWait()
        wait.now = { [self] in base.advanced(by: offset) }
        wait.pause = { [self] in
            let from = base.advanced(by: offset)
            offset += pauseSteps.isEmpty ? .milliseconds(5) : pauseSteps.removeFirst()
            onPause(from, base.advanced(by: offset))
        }
        wait.heartbeatSilence = { [self] _, _ in silence }
        return wait
    }
    func between() { offset += betweenSteps.isEmpty ? .zero : betweenSteps.removeFirst() }
    /// True from the `n`th look on (the first look is 1).
    func holds(from n: Int) -> Bool { looks += 1; return looks >= n }
}

/// AC-1: a gap spent inside `between()` (window.update) is named apart from the pause and queued main work.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600GapSplitsTimeInsideBetweenFromTheRest() async throws {
    let clock = Split600(between: [.milliseconds(1_500)], pause: [.milliseconds(5)])
    let report = try await clock.wait().until(between: clock.between) { clock.holds(from: 2) }
    #expect(report.held && report.active == .milliseconds(1_505) && report.charged == [.milliseconds(1_505)], "\(report)")
    #expect(report.timeline.count == 1, "\(report)")
    let gap = try #require(report.timeline.first)
    #expect(gap.main == .milliseconds(1_505) && gap.between == .milliseconds(1_500) && gap.rest == .milliseconds(5), "\(gap)")
    #expect(gap.description.contains("between=1500ms rest=5ms"), "\(gap)")
    #expect(report.description.contains("between=1500ms rest=5ms"), "\(report)")
}

/// AC-1: a slow pause (main-queue work that ran while the poll slept) is the rest, not `between`.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600GapChargesASlowPauseToTheRest() async throws {
    let clock = Split600(between: [], pause: [.milliseconds(1_500)])
    let report = try await clock.wait().until(between: clock.between) { clock.holds(from: 2) }
    let gap = try #require(report.timeline.first)
    #expect(gap.between == .zero && gap.rest == .milliseconds(1_500), "\(gap)")
}

/// AC-1: each long gap carries its own poll's `between`, in order; short gaps add no entry and leak nothing forward.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600GapSplitBelongsToItsOwnPoll() async throws {
    let clock = Split600(between: [.milliseconds(400), .milliseconds(100), .zero],
                         pause: [.milliseconds(10), .milliseconds(5), .milliseconds(600)])
    let report = try await clock.wait().until(between: clock.between) { clock.holds(from: 4) }
    #expect(report.timeline.map(\.main) == [.milliseconds(410), .milliseconds(600)], "\(report)")
    #expect(report.timeline.map(\.between) == [.milliseconds(400), .zero], "\(report)")
    #expect(report.timeline.map(\.rest) == [.milliseconds(10), .milliseconds(600)], "\(report)")
}

/// Adversary G2: heartbeat silence is its own field; it never shrinks the time named inside `between()` or the rest.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600GapSplitIgnoresHeartbeatSilence() async throws {
    let clock = Split600(between: [.milliseconds(400)], pause: [.milliseconds(10)])
    clock.silence = .milliseconds(300)
    let report = try await clock.wait().until(between: clock.between) { clock.holds(from: 2) }
    let gap = try #require(report.timeline.first)
    #expect(gap.main == .milliseconds(410) && gap.silent == .milliseconds(300), "\(gap)")
    #expect(gap.between == .milliseconds(400) && gap.rest == .milliseconds(10), "\(gap)")
}

/// Guard (passes before and after): the budget still ends the wait before the condition is read after a long gap.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600GuardSlowBetweenStillSpendsTheBudget() async throws {
    let clock = Split600(between: [.milliseconds(2_100)], pause: [.milliseconds(5)])
    let report = try await clock.wait().until(between: clock.between) { clock.holds(from: 2) }
    #expect(!report.held && report.active == .milliseconds(2_105) && clock.looks == 1, "\(report)")
}

private final class Spawns600: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(Int32, URL)] = []
    var failure: (any Error)?
    func record(_ pid: Int32, _ url: URL) throws {
        try lock.withLock {
            calls.append((pid, url))
            if let failure { throw failure }
        }
    }
    var all: [(Int32, URL)] { lock.withLock { calls } }
}

private struct Boom600: Error, CustomStringConvertible { var description: String { "boom" } }

private func sampler600(_ spawns: Spawns600, dir: URL = URL(fileURLWithPath: "/tmp/i600-samples")) -> MainThreadSampler {
    MainThreadSampler(label: "symlink legacy=false", threshold: .seconds(1), directory: dir,
                      spawn: { try spawns.record($0, $1) })
}

/// AC-3: once main has been silent for more than the threshold, the heartbeat spawns one sample of this process.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerSpawnsOnceAfterMainSilentPastThreshold() throws {
    let spawns = Spawns600()
    let dir = URL(fileURLWithPath: "/tmp/i600-samples", isDirectory: true)
    let sampler = sampler600(spawns, dir: dir)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(900)))
    #expect(spawns.all.isEmpty)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_100)))
    sampler.heartbeat(at: t0.advanced(by: .seconds(3)))
    let calls = spawns.all
    #expect(calls.count == 1)
    let url = try #require(calls.first?.1)
    #expect(calls.first?.0 == ProcessInfo.processInfo.processIdentifier)
    #expect(url.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path, "\(url.path)")
    #expect(url.pathExtension == "txt" && url.lastPathComponent.hasPrefix("symlink-legacy-false"), "\(url.path)")
    #expect(sampler.takeResult() == url.path)
    #expect(sampler.takeResult() == nil, "a result is reported once")
}

/// AC-3: exactly the threshold is not over it.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerWaitsUntilStrictlyOverThreshold() {
    let spawns = Spawns600()
    let sampler = sampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.heartbeat(at: t0.advanced(by: .seconds(1)))
    #expect(spawns.all.isEmpty)
    #expect(sampler.takeResult() == nil)
}

/// AC-3: a spawn failure is reported, never thrown, and is not retried.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerReportsSpawnFailure() {
    let spawns = Spawns600()
    spawns.failure = Boom600()
    let sampler = sampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_500)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(2_500)))
    #expect(spawns.all.count == 1)
    #expect(sampler.takeResult() == "sample unavailable: boom")
}

/// AC-3: between two waits the main thread is not polling, so that silence never takes the sample; one sample per
/// sampler across the waits of a test case.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerIgnoresIdleAndSamplesOncePerCase() {
    let spawns = Spawns600()
    let sampler = sampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.idle()
    sampler.heartbeat(at: t0.advanced(by: .seconds(5)))
    #expect(spawns.all.isEmpty, "silence while no wait runs")
    // A stall in a later wait of the same case is still sampled (idle does not disable the sampler).
    sampler.mainLooked(at: t0.advanced(by: .seconds(6)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(7_500)))
    #expect(spawns.all.count == 1, "a stall in the second wait is sampled")
    sampler.idle()
    sampler.mainLooked(at: t0.advanced(by: .seconds(10)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(11_500)))
    #expect(spawns.all.count == 1, "one sample per case")
}

/// Adversary G3: every main look moves the silence start, not only the first.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerFollowsEveryMainLook() {
    let spawns = Spawns600()
    let sampler = sampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.mainLooked(at: t0.advanced(by: .milliseconds(800)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_500)))
    #expect(spawns.all.isEmpty)
}

/// Adversary G4b: the wait marks every look and goes idle when it returns. Steady 5 ms polls never sample, a tick
/// after the wait never samples, and a 1.5 s pause with a tick at 1.2 s samples once, named in the report.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600WaitFeedsTheSamplerEveryLookAndGoesIdle() async throws {
    let spawns = Spawns600()
    let sampler = sampler600(spawns)
    let steady = Split600(between: [], pause: [])
    steady.onPause = { _, to in sampler.heartbeat(at: to) }
    var wait = steady.wait()
    wait.mainSampler = sampler
    let first = try await wait.until { steady.holds(from: 300) }
    #expect(first.held && first.mainSample == nil && spawns.all.isEmpty, "\(first)")
    sampler.heartbeat(at: steady.base.advanced(by: steady.offset + .seconds(5)))
    #expect(spawns.all.isEmpty, "silence after the wait returned")
    let stalled = Split600(between: [], pause: [.milliseconds(1_500)])
    stalled.onPause = { from, _ in sampler.heartbeat(at: from.advanced(by: .milliseconds(1_200))) }
    var second = stalled.wait()
    second.mainSampler = sampler
    let report = try await second.until { stalled.holds(from: 2) }
    #expect(spawns.all.count == 1, "\(report)")
    #expect(report.mainSample == spawns.all.first?.1.path, "\(report)")
    #expect(report.description.contains("mainSample=\(spawns.all.first?.1.path ?? "?")"), "\(report)")
}

/// Adversary G5: the real sample command and where it writes.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerCommandAndDirectory() {
    let output = URL(fileURLWithPath: "/tmp/i600/x.txt")
    let command = MainThreadSampler.sampleCommand(pid: 4242, output: output)
    #expect(command.executable.path == "/usr/bin/sample")
    #expect(command.arguments == ["4242", "1", "-file", "/tmp/i600/x.txt"])
    #expect(MainThreadSampler.defaultDirectory(environment: ["MADO_I600_SAMPLE_DIR": "/tmp/i600-env"]).path == "/tmp/i600-env")
    let fallback = MainThreadSampler.defaultDirectory(environment: [:])
    #expect(fallback.path.hasSuffix("/.build/crash-evidence/i600-main-samples"), "\(fallback.path)")
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    #expect(fallback.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path
        == repo.standardizedFileURL.path, "\(fallback.path)")
}

/// AC-3 on the real heartbeat thread and the real `sample` tool: a main block over 1 s during a wait is named in the
/// report, as a path or as `sample unavailable: <reason>`. Evidence only: a spawn failure never fails this test.
/// i600-locate H1: the block lasts until the sampler has fired, so a runner stall that discounts part of it only makes
/// it longer; no wall-time bound decides pass or fail, and a `sample` that cannot attach still passes.
/// i600-audfix1 M2: the block's raw cap is twice the shared floor, so a stall as long as the floor itself still leaves
/// a full floor for the 1 s threshold and the spawn. L5: the test owns this sample, so it asserts that it ended.
@Test(.timeLimit(.minutes(2))) @MainActor
func issue600RealSamplerNamesAMainBlockOverOneSecond() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("i600-sample-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let sampler = MainThreadSampler(label: "real", directory: dir)
    var wait = ActiveTimeWait()
    wait.budget = .seconds(60)
    wait.wallCap = .seconds(60)
    wait.mainSampler = sampler
    var blocked = false, endedBySampler = false
    let report = try await wait.until(between: {
        guard !blocked else { return }
        blocked = true
        let cap = ContinuousClock.now.advanced(by: ActiveTimeWait.wallFloor * 2)
        repeat { Thread.sleep(forTimeInterval: 0.05) } while !sampler.hasResult && ContinuousClock.now < cap
        endedBySampler = sampler.hasResult
    }) { blocked }
    print("[i600-sample] \(report)")
    #expect(endedBySampler, "the block ends when the sampler fires, not at its cap: \(report)")
    let sample = try #require(report.mainSample, "the sampler never fired during a 40 s main block: \(report)")
    #expect(sample.hasPrefix(dir.path) || sample.hasPrefix("sample unavailable: "), "\(sample)")
    #expect(report.description.contains("mainSample="), "\(report)")
    let ended = await sampler.waitForOwnSample(cap: .seconds(30))
    print("[i600-sample] outcome ended=\(ended) \(sampler.ownOutcome() ?? "none")")
    #expect(ended, "the test's own sample was still running after 30 s: \(sampler.ownOutcome() ?? "none")")
}

/// i600-instr WI-4: `sample` suspends the whole process while it attaches and samples, so the heartbeat goes silent
/// too. Silence while this case's own sample runs is the sample's doing, not the runner's: a gap overlapping it is
/// charged as if no sample had run. Once the sample has ended, a later silent gap is discounted as before.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600SilenceDuringOwnSampleIsCharged() async throws {
    let runs = SampleRuns()
    let spawns = Spawns600()
    let sampler = MainThreadSampler(label: "own", threshold: .seconds(1), directory: URL(fileURLWithPath: "/tmp/i600-samples"),
                                    runs: runs, spawn: { try spawns.record($0, $1) })
    let clock = Split600(between: [], pause: [.milliseconds(1_500), .milliseconds(5), .milliseconds(1_500)])
    clock.silence = .milliseconds(1_500)
    var pauses = 0
    clock.onPause = { from, to in
        pauses += 1
        if pauses == 1 { sampler.heartbeat(at: from.advanced(by: .milliseconds(1_200))) }
        if pauses == 2, let path = spawns.all.first?.1.path { runs.ended(path, at: from) }
    }
    var wait = clock.wait()
    wait.mainSampler = sampler
    let report = try await wait.until { clock.holds(from: 4) }
    #expect(spawns.all.count == 1, "\(report)")
    #expect(report.charged == [.milliseconds(1_500)], "the gap the sample overlapped is charged: \(report)")
    #expect(report.stalls == [.milliseconds(1_500)], "the silent gap after the sample ended is discounted: \(report)")
    #expect(report.held && report.active == .milliseconds(1_505), "\(report)")
}

/// i600-instr WI-4: a failed spawn started no sample, so it opens no window; silence stays discounted.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600FailedSampleSpawnKeepsTheDiscount() async throws {
    let spawns = Spawns600()
    spawns.failure = Boom600()
    let sampler = sampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_500)))
    #expect(spawns.all.count == 1)
    #expect(!sampler.sampling(from: t0, to: t0.advanced(by: .seconds(3))))
}

/// i600-instr WI-4: a sample window is open from the tick that started it until the run ends; before it, none.
@Test(.timeLimit(.minutes(1)))
func issue600SampleWindowRunsFromItsTickToItsEnd() throws {
    let runs = SampleRuns()
    let spawns = Spawns600()
    let sampler = MainThreadSampler(label: "w", threshold: .seconds(1), directory: URL(fileURLWithPath: "/tmp/i600-samples"),
                                    runs: runs, spawn: { try spawns.record($0, $1) })
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    #expect(!sampler.sampling(from: t0, to: t0.advanced(by: .seconds(5))), "no sample yet")
    let fired = t0.advanced(by: .milliseconds(1_100))
    sampler.heartbeat(at: fired)
    #expect(!sampler.sampling(from: t0, to: t0.advanced(by: .milliseconds(1_000))), "before the tick that started it")
    #expect(sampler.sampling(from: t0, to: fired))
    #expect(sampler.sampling(from: t0.advanced(by: .seconds(9)), to: t0.advanced(by: .seconds(10))), "still running")
    let path = try #require(spawns.all.first?.1.path)
    runs.ended(path, at: t0.advanced(by: .seconds(3)))
    #expect(sampler.sampling(from: t0.advanced(by: .seconds(2)), to: t0.advanced(by: .seconds(4))))
    #expect(!sampler.sampling(from: t0.advanced(by: .seconds(3)), to: t0.advanced(by: .seconds(4))), "after it ended")
}

/// i600-instr WI-4: the end of a case waits for a sample still running, so it cannot suspend the next test.
/// i600-locate H1: results, not wall time: with no time allowed, an idle registry is idle and a running run is not.
@Test(.timeLimit(.minutes(1)))
func issue600SampleRunsWaitForARunningSample() async {
    let runs = SampleRuns()
    #expect(await runs.waitUntilIdle(cap: .zero), "nothing started: idle without waiting")
    runs.started("/tmp/i600-run")
    #expect(!(await runs.waitUntilIdle(cap: .zero)), "a running run keeps the registry busy")
    #expect(!(await runs.waitUntilEnded("/tmp/i600-run", cap: .zero)))
    let ender = Thread {
        Thread.sleep(forTimeInterval: 0.3)
        runs.ended("/tmp/i600-run", at: .now)
    }
    ender.start()
    #expect(await runs.waitUntilIdle(cap: .seconds(30)), "returns once the run ended")
    #expect(runs.end(of: "/tmp/i600-run") != nil)
    #expect(await runs.waitUntilIdle(cap: .zero), "nothing running: idle without waiting")
    #expect(await runs.waitUntilEnded("/tmp/i600-never-started", cap: .zero), "a run never started is not running")
}

private func budgetSampler600(_ spawns: Spawns600) -> MainThreadSampler {
    MainThreadSampler(label: "budget", threshold: .seconds(1), directory: URL(fileURLWithPath: "/tmp/i600-samples"),
                      budgetAware: true, runs: SampleRuns(), spawn: { try spawns.record($0, $1) })
}

/// i600-instr WI-5: `sample` adds main-thread time while it attaches (2144 ms measured for a 1.5 s block), so a
/// budget-aware sampler starts only once the gap's charged time is past the wait's remaining budget: the wait has
/// already failed and the sample cannot change pass or fail.
@Test(.timeLimit(.minutes(1)))
func issue600BudgetAwareSamplerWaitsForTheRemainingBudget() {
    let spawns = Spawns600()
    let sampler = budgetSampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0, remaining: .milliseconds(1_800))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_500)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_800)))
    #expect(spawns.all.isEmpty, "a 1.8 s gap still fits the remaining budget")
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_850)))
    #expect(spawns.all.count == 1)
}

/// i600-instr WI-5: when less than the threshold is left, the threshold still applies.
@Test(.timeLimit(.minutes(1)))
func issue600BudgetAwareSamplerKeepsTheThresholdAsAFloor() {
    let spawns = Spawns600()
    let sampler = budgetSampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0, remaining: .milliseconds(300))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(900)))
    #expect(spawns.all.isEmpty)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_100)))
    #expect(spawns.all.count == 1)
}

/// i600-instr WI-5: silence the heartbeat shared inside the gap is not charged, so it does not count toward the trigger.
@Test(.timeLimit(.minutes(1)))
func issue600BudgetAwareSamplerCountsOnlyChargedTime() {
    let spawns = Spawns600()
    let sampler = budgetSampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0, remaining: .seconds(2))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(2_500)), silence: .seconds(1))
    #expect(spawns.all.isEmpty, "1.5 s charged of a 2.5 s gap")
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(3_200)), silence: .seconds(1))
    #expect(spawns.all.count == 1)
}

/// i600-instr WI-5: the wait passes its remaining budget at every look, so a gap that fits it takes no sample, and a
/// gap past it takes one, in a wait that fails as it would without the sampler.
@Test(.timeLimit(.minutes(1))) @MainActor
func issue600WaitTellsABudgetAwareSamplerItsRemainingBudget() async throws {
    let spawns = Spawns600()
    let sampler = budgetSampler600(spawns)
    let fits = Split600(between: [], pause: [.milliseconds(1_500)])
    fits.onPause = { from, _ in sampler.heartbeat(at: from.advanced(by: .milliseconds(1_400))) }
    var first = fits.wait()
    first.mainSampler = sampler
    let passed = try await first.until { fits.holds(from: 2) }
    #expect(passed.held && spawns.all.isEmpty, "\(passed)")
    let over = Split600(between: [], pause: [.milliseconds(600), .milliseconds(1_600)])
    var pauses = 0
    over.onPause = { from, _ in
        pauses += 1
        if pauses == 2 { sampler.heartbeat(at: from.advanced(by: .milliseconds(1_300))); sampler.heartbeat(at: from.advanced(by: .milliseconds(1_450))) }
    }
    var second = over.wait()
    second.mainSampler = sampler
    let failed = try await second.until { over.holds(from: 3) }
    #expect(!failed.held, "\(failed)")
    #expect(spawns.all.count == 1, "sampled only past the 1.4 s left: \(failed)")
}

/// i600-instr WI-6 (review M1): a tick that lands while main is taking a look, or that is older than the look main
/// recorded, measures a gap that already ended, so it never starts a sample.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerIgnoresATickDuringALook() {
    let spawns = Spawns600()
    let sampler = budgetSampler600(spawns)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0, remaining: .seconds(2))
    sampler.mainLooking()
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(2_500)))
    #expect(spawns.all.isEmpty, "a tick during the look")
    sampler.mainLooked(at: t0.advanced(by: .milliseconds(1_500)), remaining: .milliseconds(500))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_400)))
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(2_400)))
    #expect(spawns.all.isEmpty, "a stale tick, then 0.9 s after the new look")
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(2_600)))
    #expect(spawns.all.count == 1, "1.1 s after the new look")
}

/// i600-instr WI-6 (review M3): a finished sample names its exit status and its error text, so an attach failure on a
/// hosted runner reads as a reason, not as a path to an empty file.
@Test(.timeLimit(.minutes(1)))
func issue600SampleRunsNameTheSampleOutcome() {
    let runs = SampleRuns()
    #expect(runs.outcome(of: "/tmp/none") == nil)
    runs.started("/tmp/a")
    #expect(runs.outcome(of: "/tmp/a") == "running")
    runs.ended("/tmp/a", at: .now, status: 1, error: "sample[1]: unable to examine process\n  more\n")
    #expect(runs.outcome(of: "/tmp/a") == "exit=1 sample[1]: unable to examine process more")
    runs.started("/tmp/b")
    runs.ended("/tmp/b", at: .now, status: 0, error: "")
    #expect(runs.outcome(of: "/tmp/b") == "exit=0")
}

/// i600-instr WI-6 (review M4): a case waits only for its own sample, never for another run still open.
/// i600-locate H1: results, not wall time.
@Test(.timeLimit(.minutes(1)))
func issue600SamplerWaitsOnlyForItsOwnSample() async throws {
    let runs = SampleRuns()
    let spawns = Spawns600()
    let sampler = MainThreadSampler(label: "own", threshold: .seconds(1), directory: URL(fileURLWithPath: "/tmp/i600-samples"),
                                    runs: runs, spawn: { try spawns.record($0, $1); runs.started($1.path) })
    runs.started("/tmp/i600-other-run")
    #expect(await sampler.waitForOwnSample(cap: .zero), "no own sample: another open run is not waited for")
    #expect(!sampler.hasResult)
    let t0 = ContinuousClock.now
    sampler.mainLooked(at: t0)
    sampler.heartbeat(at: t0.advanced(by: .milliseconds(1_100)))
    #expect(sampler.hasResult)
    let path = try #require(spawns.all.first?.1.path)
    #expect(sampler.ownOutcome() == "running")
    #expect(!(await sampler.waitForOwnSample(cap: .zero)), "its own sample is still running")
    let ender = Thread {
        Thread.sleep(forTimeInterval: 0.3)
        runs.ended(path, at: .now, status: 0)
    }
    ender.start()
    #expect(await sampler.waitForOwnSample(cap: .seconds(30)), "returns once its own sample ended")
    #expect(sampler.ownOutcome() == "exit=0")
    #expect(await runs.waitUntilEnded(path, cap: .zero))
    #expect(!(await runs.waitUntilIdle(cap: .zero)), "the other run is still open")
}
