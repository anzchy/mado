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

Run only the reviewed commands by hand. Before running the Mac command set
`export MADO_HEAVY_LOCK_WAIT_SECS=$(jq -r '.macEnv.MADO_HEAVY_LOCK_WAIT_SECS' "$EVIDENCE_DIR/plan.json")`.
Keep this setting when recording and comparing. The default is 3600 seconds. Use the ordinary owner-gates tool PATH and DEVELOPER_DIR. Its lock wraps one serial Node process with four lock handoff variables removed inside the lock.

## Record each attempt

Use the same clock for both sides. Capture start and finish in Unix seconds around each command, including the entire preflight, and save its exit status immediately. Run the Mac and Linux sides concurrently. Their windows must overlap for positive time. Run the Linux batches in plan order, one at a time. Record Linux times to millisecond precision or better. The comparator rejects a batch more than 1 ms shorter than its own TAP duration, even if gaps make the total span look plausible. It also rejects negative total overhead. Retain the original invocation, times, status and output even on failure. Keep evidence and temporary logs outside selected test directories.

For Mac, prefer millisecond precision or better. When either timestamp has a fractional part, the recorded interval may be up to 1 ms shorter than the Node duration. When both are whole seconds, the allowance is 1 s to accommodate historical timestamps. For example, round 2 recorded 813 s for a reporter duration of 813.3264045 s.

Use the original Node log and matching summary from a completed owner-gates run at the measured SHA. The reference covers the successful Node lane only. Check the entire owner-gates result independently before using it for a PR. Save these files under the names in the example. Set MAC_START, MAC_END and MAC_EXIT to the recorded values. The recorders validate local inputs and bind the supplied logs by SHA-256. They do not execute the plan. Command execution, timestamps and the original pairing of a spec log with its summary still require operator review.

```sh
node scripts/perf/node-split.mjs record-mac --worktree "$PWD" --plan "$EVIDENCE_DIR/plan.json" \
  --reference "$EVIDENCE_DIR/reference-node.log" --reference-summary "$EVIDENCE_DIR/reference-summary.txt" \
  --mac-spec "$EVIDENCE_DIR/mac.log" --start "$MAC_START" --end "$MAC_END" --exit "$MAC_EXIT" \
  --mac-start "$EVIDENCE_DIR/mac-start.txt" --mac-finish "$EVIDENCE_DIR/mac-finish.txt"
```

For each batch set N to its one-based position. Supply the corresponding preflight summary, raw output, LINUX_START, LINUX_END and LINUX_EXIT.

```sh
batch=$(jq -r --argjson n "$N" '.linuxBatches[$n-1].id' "$EVIDENCE_DIR/plan.json")
node scripts/perf/node-split.mjs record-linux --worktree "$PWD" --plan "$EVIDENCE_DIR/plan.json" \
  --batch "$batch" --summary "$EVIDENCE_DIR/linux-$N-summary.txt" --tap "$EVIDENCE_DIR/linux-$N-raw.log" \
  --start "$LINUX_START" --end "$LINUX_END" --exit "$LINUX_EXIT" --out "$EVIDENCE_DIR/linux-$N.json"
```

## Compare evidence

Provide a complete `owner-gates` Node spec log **and its `DONE` summary from the same SHA**, one Mac spec/start/finish set, and one record/summary/raw-TAP triple for each planned Linux batch, in plan order:

```sh
node scripts/perf/node-split.mjs compare --worktree "$PWD" \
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

Keep raw logs intact. Each spec and TAP duration footer must end with a newline. Linux preflight adds a separate final newline around the captured output. Git setup messages may precede the single head marker. Stray TAP results in that prefix invalidate the evidence. Plans and Linux records must use unique JSON keys in every object, including names written with escape sequences.

The comparator rejects conflicting SHA or status fields, nonzero exits, incomplete TAP plans, missing or duplicated batches, and changes to the selected paths. It counts each occurrence of a test by its full suite path, title and skip reason. Sibling order may differ. Parents with identical full names share an identity. The report separates wall time from Linux setup and transfer overhead. Retain the original invocation log for operator review.

## Historical measurements and limits

Both rounds used `d63bbd447861f4b68b53698b740e67d8d4049be6`. The local experiment archive contains `stage2/results.csv` and, for each row, `mac-start.txt`, `mac-finish.txt`, `linux-{1,2,3}.json` and the corresponding preflight logs. Round 1 is in `stage2/` with `mac-r1.log`. Round 2 is in `stage2/r2/` with `mac-r2.log`. Round 2 moved `agy-audit-dispatch.test.mjs` to Linux. Only that partition seeded the reviewed list. Later additions can change the Mac count.

| Round | Mac/Linux files | Mac/Linux tests | Mac wall s | Linux wall s | TAP sum s | Overhead s | Combined s |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 78/38 | 1436/1139 | 1009 | 496.402 | 384.098 | 112.304 | 1065.937 |
| 2 | 77/39 | 1306/1269 | 813 | 653.195 | 543.490 | 109.705 | 813.000 |

The serial reference and both rounds matched 2575 cases, 2572 passes and 3 skips. Combined time runs from the earlier start to the later finish. Linux overhead subtracts the sum of TAP durations from the span of all batches, including setup, transport and operator gaps. The observed difference subtracts combined wall time from the serial reporter duration (1377.910 s). This mixes two clocks and excludes some serial startup costs. Neither difference predicts a new run.

`ci-linux-preflight/scripts/repro.mjs` keeps the first 100,000 UTF-16 code units of stdout, a newline and stderr combined for each head. Exclude the Git setup text, head marker and final wrapper newline when measuring. Round 2 measured 92,235, 93,522 and 84,556 units in batch order (92,235, 93,660 and 84,560 UTF-8 bytes). The smallest margin was 6,478 units. A larger test suite may exhaust it. If output is cut off, preserve the failed attempt, review smaller batches in the planner and rerun with a fresh plan. Editing a recorded plan or appending a footer invalidates the comparison.

## Return to the binding check

The normal path remains the worktree's complete `owner-gates.sh` and GitHub CI. For an explicit full local rerun at a clean committed head, use the documented owner-gates command and a fresh output prefix:

```sh
unset NODE_OPTIONS
.agents/skills/mado-delegator/scripts/owner-gates.sh --role delegator "$PWD" "$(git rev-parse HEAD)" <new-prefix> <reviewed-base>
```

Do not replace its full Node lane or required CI checks with a split result.
