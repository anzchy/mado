import Foundation

/// #600: polls `condition` on the main actor with a budget of time charged to the code under test.
///
/// Time between two looks is charged to the budget, except where an off-main heartbeat thread was silent too. A silence
/// both threads share means the process was suspended (the runner, not the product), so that part is named in
/// `stalls` and not charged. A gap only the main actor shows is the product's time: it is charged, and gaps over
/// `stallThreshold` are listed in `charged`. Only a gap longer than `stallThreshold` can be discounted: a short poll
/// is always charged, even if the heartbeat thread alone was descheduled. `wallCap` and the charged budget are both
/// checked before a success, so a condition that first holds after either has run out still fails; a condition that
/// holds with the charged time at or under the budget passes.
@MainActor struct ActiveTimeWait {
    struct Gap: CustomStringConvertible {
        /// When the gap ended, measured from the start of the wait.
        var at: Duration
        var main: Duration
        var silent: Duration
        /// i600-instr (#600): the part of `main` spent inside `between()` (the caller's `window.update()`) in this poll.
        var between: Duration = .zero
        /// The rest of the gap: the condition, the pause, and main-queue work that ran while the poll slept.
        var rest: Duration { main - between }
        var description: String {
            "+\(Report.ms(at))ms main=\(Report.ms(main))ms between=\(Report.ms(between))ms rest=\(Report.ms(rest))ms " +
                "heartbeatSilent=\(Report.ms(silent))ms"
        }
    }
    struct Report: CustomStringConvertible {
        var held: Bool
        var polls: Int
        var active: Duration
        var wall: Duration
        /// The parts of gaps the heartbeat was also silent for: process-wide suspensions, not charged.
        var stalls: [Duration]
        /// Gaps longer than the threshold whose charged part (heartbeat running) was itself over the threshold.
        var charged: [Duration] = []
        /// Every gap longer than the threshold, in order, for the failure diagnostic.
        var timeline: [Gap] = []
        /// i600-instr (#600): the main-thread sample this wait took: its file path, or `sample unavailable: <reason>`.
        var mainSample: String?
        var description: String {
            "held=\(held) polls=\(polls) active=\(Self.ms(active))ms wall=\(Self.ms(wall))ms " +
                "stalls=[\(stalls.map { "\(Self.ms($0))ms" }.joined(separator: ", "))] " +
                "charged=[\(charged.map { "\(Self.ms($0))ms" }.joined(separator: ", "))] " +
                "timeline=[\(timeline.map(\.description).joined(separator: "; "))]" +
                (mainSample.map { " mainSample=\($0)" } ?? "")
        }
        static func ms(_ duration: Duration) -> Int64 {
            duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
        }
    }

    var budget: Duration = .seconds(2)
    var stallThreshold: Duration = .milliseconds(250)
    /// The shared wall floor: 20 s is above the longest main-actor silence recorded on CI (16.4 s, #620 round g) plus
    /// the 2 s budget. No wait in the #507/#600 tests caps its wall time below it (i600-audfix1 M2).
    nonisolated static let wallFloor: Duration = .seconds(20)
    /// Defaults to `wallFloor`. Callers running several waits under one test time limit pass a share of that limit
    /// instead, never below the floor.
    var wallCap: Duration = ActiveTimeWait.wallFloor
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    var pause: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(5)) }
    /// How long the off-main heartbeat was silent between two instants. Nil runs a real heartbeat thread for the wait.
    var heartbeatSilence: (@MainActor (ContinuousClock.Instant, ContinuousClock.Instant) -> Duration)?
    /// i600-instr (#600): told of every look; with a real heartbeat it samples the main thread once when main has been
    /// silent too long. Nil (the default) samples nothing. Never changes the wait's result.
    var mainSampler: MainThreadSampler?

    func until(between: () -> Void = {}, _ condition: () -> Bool) async throws -> Report {
        let sampler = mainSampler
        let threshold = stallThreshold
        var onTick: (@Sendable (OffMainHeartbeat, ContinuousClock.Instant) -> Void)?
        if let sampler {
            onTick = { heartbeat, instant in
                let silence = sampler.lookedAt().map {
                    OffMainHeartbeat.silence(ticks: heartbeat.ticks(), from: $0, to: instant, threshold: threshold)
                } ?? .zero
                sampler.heartbeat(at: instant, silence: silence)
            }
        }
        let heartbeat = heartbeatSilence == nil ? OffMainHeartbeat.start(onTick: onTick) : nil
        defer { heartbeat?.stop(); sampler?.idle() }
        let silence = heartbeatSilence ?? { from, to in
            OffMainHeartbeat.silence(ticks: heartbeat?.ticks() ?? [], from: from, to: to, threshold: threshold)
        }
        let start = now()
        sampler?.mainLooked(at: start, remaining: budget)
        var report = Report(held: false, polls: 0, active: .zero, wall: .zero, stalls: [])
        var last = start
        polling: while true {
            report.wall = start.duration(to: last)
            if report.wall >= wallCap || report.active > budget || Task.isCancelled { break polling }
            if condition() { report.held = true; break polling }
            if report.active >= budget { break polling }
            let beforeBetween = now()
            between()
            let inBetween = beforeBetween.duration(to: now())
            try await pause()
            report.polls += 1
            sampler?.mainLooking()
            let looked = now()
            let gap = last.duration(to: looked)
            // A gap overlapping this case's own sample is charged whole: `sample` suspends the process, so the
            // heartbeat's silence there is the sample's doing, not a runner stall (i600-instr WI-4).
            let ownSample = sampler?.sampling(from: last, to: looked) ?? false
            let silent = gap > stallThreshold && !ownSample ? min(gap, silence(last, looked)) : .zero
            last = looked
            report.active += gap - silent
            sampler?.mainLooked(at: looked, remaining: budget - report.active)
            if silent > .zero { report.stalls.append(silent) }
            if gap - silent > stallThreshold { report.charged.append(gap - silent) }
            if gap > stallThreshold {
                report.timeline.append(Gap(at: start.duration(to: looked), main: gap, silent: silent, between: inBetween))
            }
        }
        report.mainSample = sampler?.takeResult()
        return report
    }
}

/// A thread off the main actor and the cooperative pool that records a tick about every 50 ms. When the whole process
/// is suspended its ticks stop too; when only the main actor is busy they continue.
final class OffMainHeartbeat: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ContinuousClock.Instant] = []
    private var stopped = false

    /// `onTick` runs on the heartbeat thread after each tick (i600-instr: the main-thread sampler's check).
    static func start(interval: TimeInterval = 0.05,
                      onTick: (@Sendable (OffMainHeartbeat, ContinuousClock.Instant) -> Void)? = nil) -> OffMainHeartbeat {
        let heartbeat = OffMainHeartbeat()
        let thread = Thread { heartbeat.run(interval: interval, onTick: onTick) }
        thread.name = "issue600-heartbeat"
        thread.qualityOfService = .userInitiated
        thread.start()
        return heartbeat
    }
    private func run(interval: TimeInterval, onTick: (@Sendable (OffMainHeartbeat, ContinuousClock.Instant) -> Void)?) {
        while let tick = lock.withLock({ () -> ContinuousClock.Instant? in
            if stopped { return nil }
            let tick = ContinuousClock.now
            recorded.append(tick)
            return tick
        }) {
            onTick?(self, tick)
            Thread.sleep(forTimeInterval: interval)
        }
    }
    func stop() { lock.withLock { stopped = true } }
    func ticks() -> [ContinuousClock.Instant] { lock.withLock { recorded } }

    /// The part of `from...to` that falls in a gap between ticks longer than `threshold`, counting the time since the
    /// last tick as a gap. Before the first tick there is no evidence, so that time is never silent.
    static func silence(ticks: [ContinuousClock.Instant], from: ContinuousClock.Instant, to: ContinuousClock.Instant,
                        threshold: Duration) -> Duration {
        guard let lastTick = ticks.last else { return .zero }
        var bounds = ticks
        if lastTick < to { bounds.append(to) }
        var total = Duration.zero
        for (low, high) in zip(bounds, bounds.dropFirst()) where low.duration(to: high) > threshold {
            let start = max(low, from), end = min(high, to)
            if start < end { total += start.duration(to: end) }
        }
        return total
    }
}

/// i600-instr (#600, AC-3): one main-thread sample per test case, taken when the main thread has been silent for more
/// than `threshold` during a wait. The wait marks each look on the main actor; the off-main heartbeat calls `heartbeat`
/// on every tick and, once main is silent past the threshold, starts `/usr/bin/sample` on this process without waiting
/// for it. Between waits (`idle`) silence is not main's work and is ignored. A spawn failure is reported, never thrown.
final class MainThreadSampler: @unchecked Sendable {
    typealias Spawn = @Sendable (_ pid: Int32, _ output: URL) throws -> Void
    let label: String
    let threshold: Duration
    let directory: URL
    private let spawn: Spawn
    private let runs: SampleRuns
    /// i600-instr WI-5: start only once the gap's charged time is past the wait's remaining budget too, when the wait
    /// has already failed, so the sample's own main-thread cost cannot change pass or fail.
    let budgetAware: Bool
    private var remaining: Duration?
    /// Main has started a look but not yet recorded it: a tick now measures a gap that is ending (review M1).
    private var looking = false
    private let lock = NSLock()
    private var lastLook: ContinuousClock.Instant?
    private var fired = false
    /// The spawn that `fired` started has returned or thrown, so its run is registered (or its failure recorded).
    private var settled = false
    private var result: String?
    /// The tick that started a sample and its output path; nil until one started, or when the spawn failed.
    private var window: (start: ContinuousClock.Instant, path: String)?

    init(label: String, threshold: Duration = .seconds(1), directory: URL = MainThreadSampler.defaultDirectory(),
         budgetAware: Bool = false, runs: SampleRuns = .shared, spawn: @escaping Spawn = MainThreadSampler.spawnSample) {
        self.label = label; self.threshold = threshold; self.directory = directory; self.spawn = spawn; self.runs = runs
        self.budgetAware = budgetAware
    }
    /// Whether this sampler's sample may have been running at some time in `from...to`: from the tick that started it
    /// until `runs` records its end (still open while it runs or when its end is unknown). A failed spawn has none.
    func sampling(from: ContinuousClock.Instant, to: ContinuousClock.Instant) -> Bool {
        guard let window = lock.withLock({ window }), window.start <= to else { return false }
        guard let end = runs.end(of: window.path) else { return true }
        return end > from
    }
    /// A main look; `remaining` is the wait's charged budget left after it.
    func mainLooked(at instant: ContinuousClock.Instant, remaining: Duration? = nil) {
        lock.withLock { lastLook = instant; self.remaining = remaining; looking = false }
    }
    func lookedAt() -> ContinuousClock.Instant? { lock.withLock { lastLook } }
    /// Main is about to read the clock for a look; ticks are ignored until `mainLooked` records it.
    func mainLooking() { lock.withLock { looking = true } }
    /// Waits for this sampler's own sample to end (never for another run), at most `cap`. True when no own sample
    /// is still running at return; false when `cap` ran out first (i600-locate H1: callers assert this, not wall time).
    @discardableResult func waitForOwnSample(cap: Duration = ActiveTimeWait.wallFloor) async -> Bool {
        guard let path = lock.withLock({ window?.path }) else { return true }
        return await runs.waitUntilEnded(path, cap: cap)
    }
    /// Whether this sampler has fired and its spawn has settled: it holds a sample path (its run registered) or
    /// `sample unavailable: <reason>` (i600-locate H1).
    var hasResult: Bool { lock.withLock { fired && settled } }
    /// This sampler's sample outcome (`running`, `exit=<status> <stderr>`), or nil when none was started.
    func ownOutcome() -> String? {
        guard let path = lock.withLock({ window?.path }) else { return nil }
        return runs.outcome(of: path)
    }
    func idle() { lock.withLock { lastLook = nil; looking = false } }
    /// A heartbeat tick at `instant`; `silence` is the part since the last look the heartbeat was silent too (not charged).
    func heartbeat(at instant: ContinuousClock.Instant, silence: Duration = .zero) {
        let output: URL? = lock.withLock {
            guard !fired, !looking, let lastLook else { return nil }
            let charged = lastLook.duration(to: instant) - silence
            let trigger = budgetAware ? max(threshold, remaining ?? .zero) : threshold
            guard charged > trigger else { return nil }
            fired = true
            let stem = label.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
            let url = directory.appendingPathComponent("\(stem)-\(Int64(Date().timeIntervalSince1970 * 1_000)).txt")
            result = url.path
            window = (instant, url.path)
            return url
        }
        guard let output else { return }
        do { try spawn(ProcessInfo.processInfo.processIdentifier, output); lock.withLock { settled = true } }
        catch {
            lock.withLock {
                result = "sample unavailable: \(String(describing: error))"
                window = nil
                settled = true
            }
        }
    }
    /// The sample's path or failure, once; nil when none was taken since the last call.
    func takeResult() -> String? { lock.withLock { defer { result = nil }; return result } }

    /// `MADO_I600_SAMPLE_DIR`, else `<repo>/.build/crash-evidence/i600-main-samples`, which CI uploads in the existing
    /// `app-crash-evidence` artifact.
    static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = environment["MADO_I600_SAMPLE_DIR"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/crash-evidence/i600-main-samples", isDirectory: true)
    }
    /// One second of samples of `pid`, written to `output`.
    static func sampleCommand(pid: Int32, output: URL) -> (executable: URL, arguments: [String]) {
        (URL(fileURLWithPath: "/usr/bin/sample"), ["\(pid)", "1", "-file", output.path])
    }
    /// Starts the sample and returns at once; the test never waits for it.
    static let spawnSample: Spawn = { pid, output in
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let command = sampleCommand(pid: pid, output: output)
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        // stderr goes to a file read when the run ends: an attach failure then reads as `exit=<n> <reason>`.
        let errorURL = output.appendingPathExtension("err")
        guard FileManager.default.createFile(atPath: errorURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: errorURL.path])
        }
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorHandle
        let path = output.path
        SampleRuns.shared.started(path)
        process.terminationHandler = { finished in
            try? errorHandle.close()
            let text = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            SampleRuns.shared.ended(path, at: .now, status: finished.terminationStatus, error: text)
        }
        do { try process.run() } catch {
            try? errorHandle.close()
            SampleRuns.shared.ended(path, at: .now, status: -1, error: String(describing: error))
            throw error
        }
    }
}

/// i600-instr WI-4: the `sample` runs started in this test process, when each ended and how. A case waits for its own
/// run before it returns so that the sample, which suspends the whole process while it runs, cannot reach the next test.
final class SampleRuns: @unchecked Sendable {
    static let shared = SampleRuns()
    private struct Run { var end: ContinuousClock.Instant?; var outcome: String? }
    private let lock = NSLock()
    private var runs: [String: Run] = [:]

    func started(_ path: String) { lock.withLock { runs[path] = Run() } }
    func ended(_ path: String, at instant: ContinuousClock.Instant, status: Int32 = 0, error: String = "") {
        let text = error.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let outcome = "exit=\(status)" + (text.isEmpty ? "" : " \(text.prefix(300))")
        lock.withLock { runs[path] = Run(end: instant, outcome: outcome) }
    }
    func end(of path: String) -> ContinuousClock.Instant? { lock.withLock { runs[path]?.end } }
    /// `running`, `exit=<status> <stderr on one line>`, or nil for a run never started.
    func outcome(of path: String) -> String? { lock.withLock { runs[path].map { $0.outcome ?? "running" } } }
    /// Returns once the run for `path` has ended (or was never started), or after `cap`.
    /// True when `path` is not running at return (ended or never started); false when `cap` ran out first.
    @discardableResult func waitUntilEnded(_ path: String, cap: Duration = ActiveTimeWait.wallFloor) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: cap)
        let running = { self.lock.withLock { self.runs[path].map { $0.end == nil } ?? false } }
        while running(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !running()
    }
    /// Returns once no started run is still open, or after `cap`.
    /// True when no started run is open at return; false when `cap` ran out first.
    @discardableResult func waitUntilIdle(cap: Duration = ActiveTimeWait.wallFloor) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: cap)
        let busy = { self.lock.withLock { self.runs.values.contains { $0.end == nil } } }
        while busy(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return !busy()
    }
}
