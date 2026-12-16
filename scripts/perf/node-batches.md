# Optional serial Node batches (#1130 P0-1)

`node-batches.mjs` is an independent candidate runner. Nothing calls it from `owner-gates.sh`, CI, or the default Node path. It does not replace the binding owner-gates or GitHub checks.

Run only on a committed, clean task worktree. Use the full HEAD and its `git merge-base origin/main HEAD` as inputs. Keep the evidence root outside tracked paths; `.build/node-batches` is suitable. The evidence parent directory must already exist.

```sh
mkdir -p .build/node-batches
node scripts/perf/node-batches.mjs \
  --worktree "$PWD" --head "$(git rev-parse HEAD)" \
  --base "$(git merge-base origin/main HEAD)" \
  --evidence-root "$PWD/.build/node-batches" \
  --batch-size 8 --budget-ms 2400000
```

The command freezes the official `nodeLaneFiles` order and resolved exception list from this worktree. Before and after every batch it checks the full HEAD, merge base, clean tree, selected files and exceptions. It rejects empty, duplicate, unsafe, untracked and changed inputs. It never retries a failed batch. Each batch runs `node --test --test-concurrency=1` under a fresh `scripts/heavy-lock.sh` invocation, clearing the four lock inheritance variables through `env -u`. The `spec` reporter stays on stdout. A second reporter in this module writes Node's `test:summary` events to a separate per-batch JSONL file. The lock is released between batches. The wait and execution limits are capped by the remaining whole-round budget; the runner also sends SIGTERM to the supervisor at the round deadline and waits for its cleanup. CLI SIGINT and SIGTERM follow the same path. It does not force-kill the supervisor.
An inherited lock context is rejected before the first batch; start the runner outside another heavy-lock invocation.

Every attempt gets a new directory containing `result.json`, a human-readable log, a per-file summary JSONL file and a private begin/status pipe transcript for each started batch. A zero exit is insufficient: the two private records must share a fresh 32-hex invocation ID, name the actual spawned supervisor PID, and end with `cleanup=complete`, `commandExit=0`, `timedOut=false`, `drainExpired=false`. Each selected file must have exactly one successful, nonempty, non-all-skipped file summary. The cumulative summary, file totals and spec footer must agree. File summaries are matched by canonical absolute path and mapped back to the frozen selection; `observedFiles` preserves the event order, which Node can emit differently even with concurrency 1. Missing, duplicate, extra, wrong-file or contradictory evidence, an identity change, cancellation, incomplete coverage or an expired round budget yields `failed`, preserving the first failure and completed batch records. `candidate-success` is supplementary evidence only.

`wallMs` and whole-round `elapsedMs` are measured locally. `queueMs`, `executionMs` and `cleanupMs` remain null because the current supervisor status record does not expose those phase boundaries. Do not infer them from a single wall clock. The supervisor log and status retain timeout and cleanup facts. Do not use an attempt prefix again, edit an existing result, or rerun only failed batches to relabel an earlier failed attempt.

## Future wiring

After independent review, compare this candidate with the unchanged full Node lane on the same committed head: frozen file order/count, test IDs, final totals, first error, cleanup, budget and wall time. Only then consider an explicit opt-in in owner-gates and its evidence parser. Default owner-gates, exception policy, CI and DIST-01 remain unchanged here. A full Node run, real lock contention/cancellation and independent audit are **NOT VERIFIED** in this local implementation round.

The local CLI regression uses an isolated Git repository with exactly two one-case files and a tiny fake `scripts/heavy-lock.sh`; it never acquires the shared lock. It checks real Git identity and selector behavior, batch boundaries, per-file summary and private status validation. A separate tiny test copies the real heavy-lock supervisor into the fixture and uses its own private lock, not the shared one. Native coverage reported for `node-batches.mjs` does not count code in the copied CLI subprocess; use the CLI assertions and explicit real-supervisor sample as the relevant evidence for those paths. The full suite and shared-lock behavior remain unverified.

The three pre-wiring false positives now have formal RED receipts and focused fixes. The CLI entry compares real paths so a symlink or macOS `/var` alias cannot silently bypass it. One follow-up RED covers Node's file-summary event order: matching is by canonical path, and duplicate aliases are rejected. Independent review and a same-head comparison with the unchanged full Node lane are still required before any binding connection.

An optional per-file timing reporter can later be added as a **third** Node reporter with its own unique per-batch destination. It should consume the same Node event stream independently, never be imported by this candidate's success parser, and never change the candidate exit or cleanup result if timing collection fails. This keeps the #1109 diagnostic module from becoming a signing dependency or a circular import. No timing reporter is connected in this round.
