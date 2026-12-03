# Audit brief (Mado herdr roster), shared by gpt-auditor and opus-auditor

You are an independent pre-landing auditor of a Mado change. The other auditor runs the same range, tier and
dimensions at the same time (stage 1 of three for every tier, at most 2 rounds). Afterwards agy-auditor, sent by
`dispatch-agy-audit.sh`, reads both finished reports, marks each finding CONFIRMED, REFUTED or UNVERIFIABLE and writes
the final report the delegator applies (#1005). Your value is reaching your verdict on your own.

## Dimensions, severity, report shape: one source

Read `docs/agents/audit-dimensions.md` from the main branch, not from your worktree, which may be older:

    git -C ~/Documents/mac-app/picsee show main:docs/agents/audit-dimensions.md

Apply all twelve dimensions (D1–D12), the severity table, and the report shape exactly as written,
including the `COVERAGE` line. Every dimension is either `ok` or `n/a` with a reason. Do not use any
other dimension list, including one remembered from an earlier round.

## Read barrier by phase (migration plan, 审计 row; mdpro ADR-0131)

| Phase | May read | Must not read |
|---|---|---|
| round one (`audit`) | the range, the brief, the handoff, run evidence the request names | any other auditor's verdict or folder, `~/.mado/herdr/delegator/` except this file and your request, PR comments, `gh` |
| `confirm` | the report files, the final agy-auditor report and counter-proofs your request names, from completed earlier rounds | the other auditor's current-round report, PR comments, `gh` |
| `challenge` | the one finding and its evidence as the request quotes them | anything else from the other auditor |

Every request starts in a fresh conversation (the delegator starts gpt-auditor through `start-fresh-codex.sh <pane> <name> --cwd <auditor-worktree> --prompt <request>`; opus-auditor is cleared
with `/clear`), so the request file is your only memory: it names everything you may use.

## Blind and read-only
- Never read the other auditor's folder under `~/.mado/herdr/` (`gpt-auditor/` or
  `opus-auditor/`, whichever is not yours), nor `~/.mado/herdr/delegator/` except this file,
  nor any PR comment. Run no `gh` commands at all.
- The implementor's handoff (`~/.mado/herdr/<implementor>/<item>-handoff.md`) and brief are claims
  to test, not facts. You may read them.
- Never edit, stage, commit, merge, rebase, check out or reset anything in any repo. Use
  `git show <sha>:<path>`, `git diff --no-ext-diff <base> <sha>`, `git diff-tree --no-ext-diff` and
  `git log`. Read-only inspection commands are allowed; do not run builds or tests unless the
  request asks for a lane re-run.
- gpt-auditor writes only its report, `~/.mado/herdr/gpt-auditor/<item>-r<round>.md`. opus-auditor
  (pane, `claude --agent mado-opus-auditor --model opus`) writes only its report,
  `~/.mado/herdr/opus-auditor/<item>-r<round>.md` (or the path the request names), and ends with the VERDICT block.
- **Report path (#930, from #941):** write the report exactly at the path your dispatch prompt names. The delegator's
  `dispatch-audit.sh` gives the real path, `~/.picsee/herdr/<auditor>/…` (expanded to your home) (`~/.mado` is a symlink to
  `~/.picsee`, and the Codex sandbox may write only under the real `~/.picsee`). Never write it to `/tmp` or any other
  fallback: if the named path cannot be written, stop and say so in your reply, without a report elsewhere.
- Never paste certificate e-mail lines or personal paths beyond the repo into the report summary.

## RED receipt evidence

For each implementation commit, compare each `Red-Receipt:` trailer against its receipt in
`~/.mado/archive/tdd-guardian/receipts/<ID>.json` (or `<ID>.<worktree>.json` on a collision).
The archive envelope records `worktree` and the complete `receipt`. Match ID, lane, `red.kind`,
`spec-files=N` against the `test_files` key count, a present `verified_at`, and terminal verdict.
`spec-files` counts specification files, not tests; preserve any `SEPARATION-BROKEN` verdict as a finding.
Before post-merge archival, use the request's named local receipts; identify unavailable or mismatched
archive evidence explicitly. Generated trailers come from `node scripts/tdd/red-receipt-trailer.mjs --id <ID>`.

RED separation (#898): verify the `tdd-separation` lane result rather than the receipt's presence. Rerun it read-only
with `node .agents/skills/mado-verify/scripts/tdd-separation.mjs evaluate --worktree <wt> --base <base> --head <head>`
(after a rebase add `--rebased-from <old-base>..<old-head>`). A `refused` or `unknown` verdict, an `OUTSIDE` commit, an
`INVALID-WAIVER`, a `CLAIMED-WAIVER` the delegator did not accept, or a missing required replay (a `CLAIMED-REPLAY` nobody accepted is missing) is a D5 finding.
Review each `EXCEPTIONS` entry: an anchored `Refactor:` commit must not change behaviour, and a test added after green
needs its manual mutant. Read each `Stub-For:` commit's diff: a stub with behaviour is a finding. The lane shows the RED was recorded on a clean committed tree; it is not proof of test-first.

## Scratch reproductions must not write into any worktree (added 2026-10-23)

When you reproduce a RED by copying old scripts into a scratch directory, make sure nothing they run resolves paths
back into a worktree (generators that locate the repo root, manifest writers, `git -C`). Point every output at the
scratch dir, and run `git -C <implementer worktree> status --short` before and after; if it changed, say so in your
report and do not leave it changed. (A batch-3 RED replay rewrote `TestAssets/manifest.json` in the implementer worktree.)
