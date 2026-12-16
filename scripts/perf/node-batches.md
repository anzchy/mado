# Supplementary Node comparison (#1130)

`owner-gates.sh` runs the comparison only through the explicit `--node-experiment serial|batches` CLI option. The default owner gate, its summary/evidence, CI, selector and exception policy are unchanged. A candidate success is supplementary, never formal gate evidence.

From any directory, call this worktree's own script on a clean committed head. Choose a fresh bare prefix per attempt and keep `MADO_GATES_OUT` outside tracked worktree inputs. Only `origin/main` is accepted as base. A leading `--branch` constraint is checked.

```sh
MADO_GATES_OUT=/path/to/private/evidence \
  /path/to/worktree/.agents/skills/mado-delegator/scripts/owner-gates.sh \
  --node-experiment serial /path/to/worktree "$(git -C /path/to/worktree rev-parse HEAD)" compare-serial
MADO_GATES_OUT=/path/to/private/evidence \
  /path/to/worktree/.agents/skills/mado-delegator/scripts/owner-gates.sh \
  --node-experiment batches /path/to/worktree "$(git -C /path/to/worktree rev-parse HEAD)" compare-batches
```

Both modes use the official complete Node file list, `--test-concurrency=1`, the `spec` reporter, and a whole-round 2400-second budget. `serial` is an instrumented single batch, while `batches` uses groups of eight and releases the heavy lock between them. Each batch acquires the worktree's real supervisor once, with all four inherited lock variables cleared. The runner forwards cancellation and deadline SIGTERM to the supervisor and waits for its cleanup; it never force-kills it. A failed batch is never rerun to make the attempt green.

Before and after each batch the runner checks full HEAD, merge base, exact `origin/main` tip, clean tree, and frozen selected files and exceptions. It requires one successful, nonempty file summary per selected file, matching cumulative and `spec` totals, plus private supervisor begin/status records with actual PID, fresh ID, complete cleanup, zero command exit, `timedOut=false` and `drainExpired=false`. Summaries are matched by canonical absolute path while `observedFiles` retains event order. Any mismatch, missing/contradictory status, timeout, cancellation, identity drift or expired round budget fails with the first reason preserved.

An output prefix is exclusive across formal and experimental runs. Existing formal files, experiment directories, symlinks and concurrent claims refuse without overwrite. Experiments write only `<prefix>-attempt/preflight.txt`, `runner.log`, and a randomized attempt directory with `result.json`, per-batch human logs, authoritative file summaries, private supervisor records and raw timing events. They never write formal `summary.txt`, `DONE` or `node=0`.

`result.json` records measured whole-round and batch wall time, batch intervals, verified test totals, last progress, all observed file/case timing, duplicate occurrence numbers, skip/todo status and available reasons, and Top 15 files. Advisory timing I/O or parsing errors produce warnings and `diagnostics.complete=false` without changing the actual test verdict. Queue, active wait, cleanup duration and process-start measurements remain `null` where the supervisor exposes no timestamps. The timing parser never signs off test completion.

The direct runner CLI remains available for isolated fixtures:

```sh
mkdir -p .build/node-batches
node scripts/perf/node-batches.mjs --worktree "$PWD" --head "$(git rev-parse HEAD)" \
  --base "$(git merge-base origin/main HEAD)" --evidence-root "$PWD/.build/node-batches" \
  --batch-size 8 --budget-ms 2400000
```

To return to the binding path, omit `--node-experiment`. Full Node comparison, real shared-lock contention/cancellation and independent audit are NOT VERIFIED in this local round. Focused CLI tests use an isolated Git repository with two one-case files and a tiny fake supervisor; one separate tiny fixture copies the real supervisor with a private lock. Default formal owner-gates and GitHub CI remain binding.
