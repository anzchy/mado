# Node timing diagnostic (#1109, #1130 P0-2)

This is a standalone, read-only diagnostic. It does not modify owner-gates, its selection, or its exit status. It has no third-party dependencies. Run it from the worktree root so tests inside that worktree receive stable repository-relative file identities. Different directories with the same basename remain distinct. Files outside the worktree retain absolute paths.

## Record a focused run

```sh
node --test --test-concurrency=1 --test-reporter=./scripts/perf/node-timing-reporter.mjs scripts/perf/node-timing.test.mjs > .build/node-timing-events.ndjson
status=$?
node scripts/perf/node-timing.mjs .build/node-timing-events.ndjson --budget-ms 1800000 --out .build/node-timing-report.json
exit "$status"
```

Capture the tested command's status immediately. The offline diagnostic exits zero for a parsed report, even when tests failed or a budget warning fired; its own input/usage errors exit 2. `--out` exclusively creates a fresh file: an existing regular file, the input path, or an existing symlink/hardlink is refused without changing its bytes. Use a new output path for every attempt. The diagnostic never authorizes a gate pass. Retain failed and interrupted event streams. Do not run the full Node lane just to populate this diagnostic.

For a short local comparison, Node can emit both formats in one test command:

```sh
node --test --test-concurrency=1 \
  --test-reporter=spec --test-reporter-destination=.build/sample-spec.log \
  --test-reporter=./scripts/perf/node-timing-reporter.mjs --test-reporter-destination=.build/sample-timing.ndjson \
  scripts/perf/node-timing.test.mjs
status=$?
node scripts/perf/node-timing.mjs .build/sample-timing.ndjson --out .build/sample-timing-report.json
exit "$status"
```

The focused regression exercises this two-reporter invocation with real nested, skipped, todo, and failed tests and two same-named files in different directories. This command is only a local sample; the existing owner-gates command still uses its original spec reporter.

The report lists each file and case with Node's measured duration. The command prints the slowest 15 executed entry files to stderr. Under `--test-concurrency=1`, each Node file summary closes one entry run. Imported tests keep their true definition path in `case.file` and the executed entry path in `case.entryFile`. The same imported helper can therefore occur once under each entry without merging its occurrences or entering the file ranking twice. The entry's duration comes from its file summary. Every entry summary's counts must match only the enclosed results; duplicate summaries, crossed starts/results, and unmatched terminal totals stay incomplete. Older synthetic streams without file summaries retain file-based grouping and count checks.

A `cases` row retains the observed `kind` (`test` or `suite`), nesting, and occurrence number for repeated names within one entry/definition file/depth/kind. A skipped or todo row carries its exact string `reason`, or `null` when Node supplied no text. Case `exclusive_ms` subtracts direct child durations from the parent. This prevents counting suite parents and children twice. The validated terminal `counts.tests` excludes `counts.suites`. A failing `test.todo` stays `todo` with `todoFailed: true`; it does not count as a failed command. Results with no measured duration remain `null`. When Node provides terminal counts, the summary and all observed result rows must agree; older synthetic streams without counts remain accepted under the original checks. A truncated, unsupported, or malformed stream retains `lastProgress` and has unknown total duration and headroom. The actual tested process status remains the shell's `status`, not the report's inferred `exitCode`.

Use a previous JSON report to compare the same repository-relative file identities:

```sh
node scripts/perf/node-timing.mjs .build/new-events.ndjson --baseline .build/old-report.json --budget-ms 1800000 --out .build/new-report.json
```

`delta_ms` is current minus baseline file duration. `warning` flags regressions greater than `--warning-ms` (default 0); `budgetWarning` flags a completed overall duration above `--budget-ms` (default 1,800,000). Warnings never change either command's status. Missing or incomparable baseline entries remain `null`. The optional observations file may contain measured `processStarts`, `activeWaitMs`, and `lockWaitMs` as nonnegative numbers; no process or wait counts are inferred from test duration. Without reliable observations, all three fields are `null`.

For batch diagnosis, write a distinct spec and NDJSON destination for each batch, save that batch command's exit code immediately, then run this offline CLI once per batch. The resulting JSON is the interface for `files`, `cases`, `lastProgress`, `duration_ms`, `headroom_ms`, and optional baseline deltas. A batch wrapper must retain its own exit, timeout, lock, and identity evidence; this diagnostic neither runs batches nor signs a gate result.

## Read an existing owner-gates spec log

```sh
node scripts/perf/node-timing.mjs /path/to/owner-gates-node.log --spec-log --budget-ms 1800000
```

The historical mode requires one consistent set of Node footer totals and matching result rows. A passing log ends at the duration footer; a known failing log may carry Node's failure details after it. The parser can report the measured total and remaining budget, or the last visible result for an interrupted log. Unknown tail formats, contradictory counts, and footer-only text stay incomplete. The spec log has no reliable per-file identity or process/wait observations, so file and case rankings stay empty and those observations stay unknown. A truncated 1,800-second run is a lower bound on elapsed time, not a completed 1,800-second suite. This tool never edits the original log.

The earlier skip/todo, unknown-event, footer-only, failing-log, and symlinked-CLI findings have focused RED/GREEN receipts in this local repair. The parser recognizes the observed Node 24 spec forms; another Node version or failure-detail shape can remain unknown. A valid-looking footer is not proof of the tested command's actual exit or that every error detail was captured. Review raw evidence before wiring this diagnostic into a gate.

## Local evidence and limits

The focused fixtures run real Node test processes for nested passes, skips, passing and failing todo cases, ordinary failures, an immediately aborted test, and tests registered by an imported file in two entry files. Both Node 22 and Node 24 accept the original two-file import probe with two cases and one ranked entry. A read-only analysis of the completed #1120 owner-gates Node log found 2,630 tests, 1 suite, 2,627 passes, 3 skips, 1,631,522.457375 ms measured total, and 168,477.542625 ms headroom against 1,800,000 ms; it remained `complete: true`. The referenced interrupted `i1060-fix1-da1a3a21-delegator-gates-node.log` remains incomplete with unknown duration/headroom. These historical observations do not establish current full-suite performance or resolve the 1,800-second timeout.
