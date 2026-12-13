# Optional Node split measurement

`node-split.mjs` prepares and compares a supplementary Mac/Linux Node test experiment. It does not change `owner-gates.sh`, GitHub CI, required checks, or the default Node lane. A `MATCH` result compares evidence; it does not sign off a change.

## Prepare a reviewed plan

Use the script **from the worktree being measured**. The worktree must be at the full requested SHA with no tracked changes. `plan --worktree` rejects a different worktree when its `owner-gates-tools.mjs` or `node-lane-exceptions.json` differs byte for byte from the script's copies. For historical evidence from another SHA, first check that both files at that SHA match the tool's source; otherwise use that SHA's own reviewed tool. Do not use a plan from a changed selector.

```sh
SHA=$(git rev-parse HEAD)
EVIDENCE_ROOT="$PWD/.build/node-split"
mkdir -p "$EVIDENCE_ROOT"
EVIDENCE_DIR=$(mktemp -d "$EVIDENCE_ROOT/${SHA}-XXXXXXXX")
node scripts/perf/node-split.mjs plan --worktree "$PWD" --head "$SHA" --out "$EVIDENCE_DIR/plan.json"
```

Create a fresh `EVIDENCE_DIR` for **every** attempt, even at the same SHA. Keep failed attempts in their own directories; never reuse or overwrite a previous run's logs.

The tool calls the actual `nodeLaneFiles` selector and `readExceptions`. Its frozen Linux allowlist contains the 39 paths verified in the second stage of the experiment. It rejects a missing allowlisted file. Every new selected test stays on Mac until reviewed and explicitly added. In particular, `scripts/tdd/swift-lane.test.mjs` stays on Mac. The JSON contains the full SHA, exception paths, both disjoint file lists, and command argv arrays. The Linux entries are the existing `ci-linux-preflight/scripts/preflight.sh repro` commands for an explicitly selected commit. They are **plans only**: this tool does not start SSH, upload code, run a preflight, or dispatch CI.

Inspect `plan.json` before each run. For shell-quoted display of its commands (requires `jq`), use:

```sh
jq -r '.commands.mac | @sh' "$EVIDENCE_DIR/plan.json"
jq -r '.linuxBatches[].command | @sh' "$EVIDENCE_DIR/plan.json"
```

Run only the reviewed commands by hand. The Mac argv keeps the regular `scripts/heavy-lock.sh` and one serial `node --test --test-concurrency=1 --test-reporter=spec` process, with the same four lock handoff variables removed as in `owner-gates.sh`. Use its ordinary tool PATH and `DEVELOPER_DIR`. Save the raw spec log, start/end epoch seconds, full head, tracked-clean and partition checks, wall seconds, exit code, and counts. For each Linux batch, retain the requested files, exact argv, start/end timestamps and exit code in a record JSON, plus the reviewed preflight's summary and raw TAP output. Keep evidence from every batch, including failed ones; a failure will make comparison refuse.

The comparator requires these exact `key=value` fields (one per line) in `mac-start.txt`:

```text
start_epoch=1790000000
head=<full-40-character-SHA>
tracked_clean=yes
path_count=<number of plan.mac files>
node_suites_exact_match=yes
partition_disjoint_cover=yes
```

`start_epoch` is an integer Unix timestamp in seconds. `head` must equal `plan.head`; the two `yes` list checks attest that the current selector output matched the saved plan and that its Mac/Linux paths form an exact disjoint cover. In `mac-finish.txt`, the required fields are:

```text
end_epoch=1790000100
wall_seconds=100
exit_code=0
```

`end_epoch` is an integer Unix timestamp after `start_epoch`; `wall_seconds` must equal their difference. The raw Mac spec log supplies its own unique `ℹ tests`, `suites`, `pass`, `fail`, `cancelled`, `skipped`, `todo` and `duration_ms` footer. Extra descriptive fields such as `start_local`, `end_local`, `report_task`, `developer_dir` and `loadavg` are allowed.

Each Linux batch needs one JSON record with these exact keys and value types:

```json
{
  "start": 1790000000.25,
  "end": 1790000045.75,
  "exit": 0,
  "files": ["<each path from this plan batch, in order>"],
  "cmd": ["<each argv element from this plan batch's command, in order>"]
}
```

`start` and `end` are numeric Unix seconds; `end` must exceed `start`, and batches must not overlap. `files` and `cmd` must equal the corresponding `plan.linuxBatches[i].files` and `.command` arrays exactly. Use the preflight's actual summary and raw TAP output for the other two `--linux` arguments. The summary must end in `DONE` and uniquely report the expected SHA, `outcome=MATCH` and exit 0; the TAP must uniquely mark the same head and contain a complete footer and final plan. No local host paths belong in the plan or repository documentation.

## Compare evidence

Provide a complete `owner-gates` Node spec log **and its `DONE` summary from the same SHA**, one Mac spec/start/finish set, and one record/summary/raw-TAP triple for each planned Linux batch, in plan order:

```sh
node scripts/perf/node-split.mjs compare \
  --plan "$EVIDENCE_DIR/plan.json" \
  --reference "$EVIDENCE_DIR/reference-node.log" \
  --reference-summary "$EVIDENCE_DIR/reference-summary.txt" \
  --mac-spec "$EVIDENCE_DIR/mac.log" \
  --mac-start "$EVIDENCE_DIR/mac-start.txt" \
  --mac-finish "$EVIDENCE_DIR/mac-finish.txt" \
  --linux "$EVIDENCE_DIR/linux-1.json" "$EVIDENCE_DIR/linux-1-summary.txt" "$EVIDENCE_DIR/linux-1-raw.log" \
  --linux "$EVIDENCE_DIR/linux-2.json" "$EVIDENCE_DIR/linux-2-summary.txt" "$EVIDENCE_DIR/linux-2-raw.log" \
  --linux "$EVIDENCE_DIR/linux-3.json" "$EVIDENCE_DIR/linux-3-summary.txt" "$EVIDENCE_DIR/linux-3-raw.log" \
  --out "$EVIDENCE_DIR/comparison.json"
```

The comparator refuses wrong or conflicting SHA/status fields, nonzero exits, incomplete footers or TAP plans, missing/duplicated batches, paths, tests, suites or skips, and changed titles, nesting, repetitions or skip reasons. It reports observed wall time and Linux setup/transfer overhead separately. The Mac start/finish records are operator evidence, not a cryptographic command attestation; retain the original invocation log as well.

The archived stage-2 experiment at its R4 commit had 2575 tests, 2572 passes, 3 skips and no failures in the original serial lane and both split rounds, with exact title/status matches. The original Node spec took 22:58; round 1 combined elapsed time was 17:46 with about 112 seconds of Linux overhead; round 2 was 13:33 with about 110 seconds of Linux overhead. Those are observations at that commit and machine state, not a predicted gain for a new head. The tool's own test file is a new Mac test by default, so current plan counts may differ from the archived 77/39 partition.

## Return to the binding check

The normal path remains the worktree's complete `owner-gates.sh` and GitHub CI. For an explicit full local rerun at a clean committed head, use the documented owner-gates command and a fresh output prefix:

```sh
unset NODE_OPTIONS
.agents/skills/mado-delegator/scripts/owner-gates.sh --role delegator "$PWD" "$(git rev-parse HEAD)" <new-prefix> <reviewed-base>
```

Do not replace its full Node lane or required CI checks with a split result.
