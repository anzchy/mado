# Node timing diagnostic (#1109, #1130 P0-2)

This is a standalone, read-only diagnostic. It does not modify owner-gates, its selection, or its exit status. It has no third-party dependencies. Run it from the worktree root so tests inside that worktree receive stable repository-relative file identities. Different directories with the same basename remain distinct. Files outside the worktree retain absolute paths.

## Record a focused run

```sh
node --test --test-concurrency=1 --test-reporter=./scripts/perf/node-timing-reporter.mjs scripts/perf/node-timing.test.mjs > .build/node-timing-events.ndjson
status=$?
node scripts/perf/node-timing.mjs .build/node-timing-events.ndjson --budget-ms 1800000 --out .build/node-timing-report.json
exit "$status"
```

Capture the tested command's status immediately. The offline diagnostic exits zero for a parsed report, even when tests failed or a budget warning fired; its own input/usage errors exit 2. It never authorizes a gate pass. Use a fresh evidence path for each attempt and retain failed and interrupted event streams. Do not run the full Node lane just to populate this diagnostic.

The report lists each file and case with Node's measured duration. The command prints the slowest 15 files to stderr. Each file uses its Node file summary duration when present; otherwise it sums only top-level tests. Case `exclusive_ms` subtracts direct child durations from the parent. This prevents counting suite parents and children twice. Results with no measured duration remain `null`. A final overall Node summary is required for `complete: true`; a truncated or malformed stream retains `lastProgress` and has unknown total duration and headroom. The actual tested process status remains the shell's `status`, not the report's inferred `exitCode`.

Use a previous JSON report to compare the same repository-relative file identities:

```sh
node scripts/perf/node-timing.mjs .build/new-events.ndjson --baseline .build/old-report.json --budget-ms 1800000 --out .build/new-report.json
```

`delta_ms` is current minus baseline file duration. `warning` flags regressions greater than `--warning-ms` (default 0); `budgetWarning` flags a completed overall duration above `--budget-ms` (default 1,800,000). Warnings never change either command's status. Missing or incomparable baseline entries remain `null`. The optional observations file may contain measured `processStarts`, `activeWaitMs`, and `lockWaitMs` as nonnegative numbers; no process or wait counts are inferred from test duration. Without reliable observations, all three fields are `null`.

## Read an existing owner-gates spec log

```sh
node scripts/perf/node-timing.mjs /path/to/owner-gates-node.log --spec-log --budget-ms 1800000
```

The historical mode requires exactly one complete set of Node footer totals and a terminal `ℹ duration_ms` line. It can report the measured total and remaining budget, or the last visible result for an interrupted log. The spec log has no reliable per-file identity or process/wait observations, so file and case rankings stay empty and those observations stay unknown. A truncated 1,800-second run is a lower bound on elapsed time, not a completed 1,800-second suite. This tool never edits the original log.

## Local evidence and limits

The focused fixture runs a real Node test process with a nested passing case and a separate failing case. On this worktree, the direct focused suite passed 9/9 tests, including the fixture and offline CLI warning regression. In-process V8 coverage for these two modules was 98.10% lines, 77.34% branches, and 95.00% functions; the subprocess fixture also exercises the reporter and is not included in those in-process percentages. A read-only analysis of historical `i967-r5-node.log` yielded 1,228,081.0435 ms and 571,918.9565 ms against an 1,800,000 ms budget for that historical completed run. The referenced `i1060-fix1-da1a3a21-delegator-gates-node.log` is incomplete: its duration and headroom are unknown. These observations do not establish current full-suite performance or resolve the 1,800-second timeout.
