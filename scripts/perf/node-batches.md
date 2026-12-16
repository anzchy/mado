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

The command freezes the official `nodeLaneFiles` order and resolved exception list from this worktree. Before and after every batch it checks the full HEAD, merge base, clean tree, selected files and exceptions. It rejects empty, duplicate, unsafe, untracked and changed inputs. It never retries a failed batch. Each batch runs `node --test --test-concurrency=1 --test-reporter=spec` under a fresh `scripts/heavy-lock.sh` invocation, clearing the four lock inheritance variables through `env -u`. The lock is released between batches. The wait and execution limits are capped by the remaining whole-round budget; the runner also sends SIGTERM to the supervisor at the round deadline and waits for its cleanup. CLI SIGINT and SIGTERM follow the same path. It does not force-kill the supervisor.
An inherited lock context is rejected before the first batch; start the runner outside another heavy-lock invocation.

Every attempt gets a new directory containing `result.json`, a log and an independent `MADO_HEAVY_STATUS_PATH` record for each started batch. A zero exit is insufficient: the supervisor record must exist and agree on `cleanup=complete`, `commandExit=0`, `timedOut=false`, and `drainExpired=false`. A complete successful Node spec footer is also required for each batch. Missing or contradictory evidence, an identity change, cancellation, incomplete coverage or an expired round budget yields `failed`, while preserving the first failure and completed batch records. `candidate-success` means all frozen batches completed under these checks; it is supplementary evidence only.

`wallMs` and whole-round `elapsedMs` are measured locally. `queueMs`, `executionMs` and `cleanupMs` remain null because the current supervisor status record does not expose those phase boundaries. Do not infer them from a single wall clock. The supervisor log and status retain timeout and cleanup facts. Do not use an attempt prefix again, edit an existing result, or rerun only failed batches to relabel an earlier failed attempt.

## Future wiring

After independent review, compare this candidate with the unchanged full Node lane on the same committed head: frozen file order/count, test IDs, final totals, first error, cleanup, budget and wall time. Only then consider an explicit opt-in in owner-gates and its evidence parser. Default owner-gates, exception policy, CI and DIST-01 remain unchanged here. A full Node run, real lock contention/cancellation and independent audit are **NOT VERIFIED** in this local implementation round.

The local CLI regression uses an isolated Git repository with exactly two one-case files and a tiny fake `scripts/heavy-lock.sh`; it never acquires the shared lock. It checks real Git identity and selector behavior, batch boundaries, status validation and corrupt footers in about 4 seconds on the development Mac. Native coverage reported for `node-batches.mjs` does not count code in the copied CLI subprocess, so its line percentage remains 67.49% even when these CLI checks pass. The fixture is a contract probe, not evidence that the production supervisor was exercised.

Pre-wiring probes found three open fail-closed gaps: a batch containing two selected files can report a self-consistent footer after executing only one and be marked `candidate-success`; a status record with a foreign ID/PID is accepted; and invoking the CLI via macOS's `/var` alias may exit 0 without starting an attempt. Keep this runner out of binding gates until those cases have formal RED tests and fixes. The isolated fixture normalizes its temporary path with `realpathSync` so its passing tests can exercise the remaining CLI behavior; that normalization does not fix the CLI alias case.
