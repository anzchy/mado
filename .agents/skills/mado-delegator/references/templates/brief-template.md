# <implementer> task: <WP or #issue> — <one-line summary> (delegator, <date>)

You are **<implementer>**. New task, fresh session. Issue #<n>.
Worktree: `~/Documents/mac-app/picsee-wt/<issue>-<slug>` (branch `<branch>`, created from origin/main ≥ <sha7> by the delegator; a fix round continues in this same worktree).
One task, one worktree (#901, owner 2026-11-25): work, commit, run gates and mado-verify only in this task worktree. Never edit in your pane home (the fixed worktree named after your pane: identity and marker only) or in another task's worktree.
Target marker: the delegator runs `.agents/skills/mado-delegator/scripts/new-task-worktree.sh <issue> <slug> …`, which calls `node .agents/skills/mado-verify/scripts/mark-target.mjs <pane-home> <briefed-worktree> <issue-number> <Report-Task> <absolute-handoff-path> [<task-branch>]` before dispatch (fix rounds call mark-target.mjs directly). This writes JSON `{worktree, branch, issue, task, handoff}` in the pane home's `.build/mado-verify/target-worktree` and the task identity in the worktree's `.build/mado-verify/task-identity.json`. The implementer checks it but does not rewrite it; the old one-line marker is invalid.
Size check (delegator, before dispatch; #916): a UI ticket that touches a file over ~500 lines or adds more than one panel/group is split into vertical slices, one brief each; this brief is one slice: <slice and its siblings, or `no split needed: <reason>`>. Why: #871 bundled five concerns in one brief and PR #909 needed six fix rounds.
Tier **<Low|Medium|High>** because <reason>. Under the 2026-10-25 override, every tier receives independent `opus-auditor` review.

## Read first
- `AGENTS.md` (binding: test-first, named-path staging, commit format, ledger md+html, heavy lock, dangerous commands).
  Codex loads it itself; tell Kimi explicitly.
- `docs/feature-ledger.md` rows <IDs>; plan section <WP>; ADRs <list>; `docs/validation/P<n>.md` §<WP>.
- `gh issue view <n>`. User decisions to honour, quoted: 「…」.
- If UI changes: [`docs/agents/ui-parity-contract.md`](../../../../../docs/agents/ui-parity-contract.md), `design/DESIGN.md`, native mapping, and the exact HTML states mapped in plan §1.3.

## Today / wanted
<what happens now, with evidence (file:line, device run); what must happen instead>

## UI design contract (required for user-visible UI; otherwise write `无 UI 变化`)

Use [`docs/agents/ui-parity-contract.md`](../../../../../docs/agents/ui-parity-contract.md). Before coding, pin the design Git tree OID plus HTML/manifest SHA256 and list **each** affected `states/manifest.json` name, HTML path, viewport, appearance, plan §1.3 work package, ledger ID and native entry point. Split wide/compact, light/dark and visible/hidden states into separate rows; mark states outside this work package `PENDING`, not passed.

| State / HTML | Design hashes | Viewport / appearance / scale | Native user path + fixture | Ledger / WP | Native exception + source | Proof / remaining limits |
|---|---|---|---|---|---|---|
| `<manifest name>` / `<states/file.html>` | `<tree OID; HTML SHA256; manifest SHA256>` | `<width×height; light/dark; @1x/@2x>` | `<steps + deterministic input>` | `<ID / Pn-nn>` | `<specific mapped exception or 无>` | `<region/behavior/focus/a11y/zh-en checks; NOT VERIFIED items>` |

Define comparison regions, measurement coordinates and any dynamic-data masks before seeing the App screenshot. Implement from the design token/component contract; do not treat browser mockup clicks as native behavior. Device evidence requires a signed sandboxed App at matching viewport/appearance and raw reference/native PNGs tied to source/build SHAs outside the repo. A visual match alone never upgrades the ledger to `Shipped`.
List every changed reachable state and required viewport/appearance/scale/language/action. Before merge each needs green design-derived assertions (`AUTO-PASS`, below), both audits, and the delegator's `Device-Smoke:` of the changed path; signed parity against the HTML runs in batches. `PENDING` requires an unreachable state and named future work package.

### Design-derived assertions (written first; the delegator pre-fills the left columns)

Each changed state gets one row per design rule it depends on. The delegator copies selector, property and media range from the pinned CSS **before dispatch**; the implementer writes these tests as the **first RED** of the UI work item, using `PinnedDesign` (`Packages/MadoKit/Tests/MadoMacUITests/PinnedDesign.swift`: `assertLength`, `assertEdges`, `assertFont`, `assertColor`) against the **rendered frame**, not layout inputs or constants.

| State | Selector · property · `@media` range | Viewports to assert | Rendered-frame test | Content pressure |
|---|---|---|---|---|
| `<manifest name>` | `<.grid-footer · padding · max-width: 1023px>` | `<both sides of every breakpoint the rule has, plus the manifest viewport>` | `<test name>` | `<longest zh/en label; scroll bar on/off; column-count boundary widths>` |

- Assert on both sides of every breakpoint. A hard-coded value that matches the CSS at one viewport only is a failing implementation (P3-10 footer 7/2 pt vs 12/6 pt; #136 Inspector 220 vs 195 pt at 960).
- Include content pressure: the longest English and Chinese label (#136 labels overflowed 48 pt), the scroll bar taking width (P3-01 lost a column), and the window widths where the column count changes.
- No state is `AUTO-PASS` until all its rows are green. A row that can't be asserted gets `NOT VERIFIED` and a reason in the handoff, never a silent omission.
- Auditors check each row against the pinned CSS; a missing row is at least Medium for a user-visible state.

### Layout invariants (required for UI work; otherwise write `无 UI 变化`; #916)

Why: several PR #909 rounds fixed the same clipped or wrapped label, zh-Hans vs English, one instance per round.
- **Both languages.** Every changed label, button and field is built and asserted in English and zh-Hans (inject the localizer, as `AppTests/Issue218LayoutFixTests.swift` does; do not swap strings into a layout made for the other language).
- **Runtime-measured fit.** Assert fit on the rendered control through `AppTests/LayoutFitSupport.swift` (`layoutButtonMeasure`/`layoutLabelMeasure` + `expectLayoutFits`, the reviewed `LayoutFit.margin`, #912), with the real system font. A failure writes `.build/layout-evidence/`.
- **No hand-picked widths.** No width, inset or column constant chosen to fit today's strings; derive it from the measured content or the pinned design token. An exact fit with 1 pt slack is a failure.
- List each changed group with its controls and the proving test: <group · controls · test>.

## Interaction & lifecycle (required for a new or changed mode, panel or async load; otherwise write `无交互/生命周期变化`)

Use [`docs/agents/interaction-lifecycle-checklist.md`](../../../../../docs/agents/interaction-lifecycle-checklist.md).
One row per case — Esc, focus, refresh, close, relaunch, cancel mid-load, tasks cancelled on close, late/stale
completion — or `n/a` with a reason. Visual dimensions stay in the UI sections above; do not repeat them here.

| Case | Start state | Event sequence | Expected result | Proving test or device run |
|---|---|---|---|---|
| `<case>` | `<…>` | `<…>` | `<…>` | `<test name / Device-Smoke step / n/a: reason>` |

## WI-0 — probe the risky seam first (only if an assumption needs the device)
<exact probe; throwaway code allowed, never committed; what to record; "if it can't be delivered, record NOT VERIFIED
and continue"; "if <bad outcome>, stop and report — that is High">

## Acceptance
- AC-1 … (each testable, tied to ledger rows)
- AC-n Ledger: only text after 「限制：」 may change; never above Partial without a device record; md+html in the same
  commit (`node scripts/ledger/build.mjs`); acceptance sentences are the delegator's (separate commit quoting the user).

## Ownership
**You own, and may edit:** <files / exact hunks>. **Not yours:** <files>. Shared with <other implementer>: <split>.
(Delegator: list real paths here; `overlap-check.py claim` reads them before dispatch.)
If a needed change crosses a fence: stop, propose the minimal hunk, ask in your final reply.

## Test-first
- Codex: `$tdd-guardian-workflow` (plan → design tests + spec adversary → per-WI RED receipt → implement → verify →
  coverage). Receipt IDs `<WP>-WI-n`.
- Kimi / no plugin: write the tests first; run only them
  (`scripts/heavy-lock.sh swift test --package-path Packages/MadoKit --filter <Name>`); paste the FAILING assertion
  output (not compile errors) in the handoff; implement; rerun the same filter; paste GREEN.
- Test matrix: every applicable Interaction & lifecycle row becomes a matrix entry (or a named device run) before
  implementation; the handoff maps row → test.
- Changing an existing assertion: only where it asserts the old behaviour; list before/after/why.
- **RED separation (#898, owner 2026-11-25):** no tracked production file may differ from the RED record's `head_sha`
  when the RED is recorded (a new, still untracked production file counts too). Compile stubs go in their own earlier
  commit: signatures only, no behaviour (`fatalError`/throwing), with a `Stub-For: <receipt-ID>` trailer per receipt it
  serves; then record the RED on that clean production tree. A WI's implementation commit is the one carrying its
  `Red-Receipt:` trailer, and the RED's `head_sha` must be a strict ancestor of it. Anything else is a SEPARATION
  breach: re-record the receipt under a new ID on a clean tree, or the item returns. A behaviour-preserving refactor
  commit carries `Refactor: <receipt-ID> <why>` in its trailer block and comes after that receipt's implementation
  commit; any other production commit outside a RED window is refused. A stub commit whose RED window then changes no
  production file needs a replay. Tests strengthened after green need a manual mutant in the handoff. Only the
  delegator issues a waiver; a waiver file is only a claim until the delegator accepts it in its own run. One you write
  never counts.
  The `tdd-separation` lane checks this; it shows the RED was recorded on a clean committed tree, not that the work
  was test-first.

## Gates
Run this branch's `.agents/skills/mado-delegator/scripts/owner-gates.sh --precheck <worktree> <head-sha> <prefix> [mainTip]` first on a clean committed head, after `git diff --check`. It classifies the pinned diff with the full selector: `native=1` runs Swift and coverage under their existing heavy locks, `native=0` skips both; `node=1` runs a partial Node selection of affected tests under the heavy lock and lists each file and reason, `node=0` skips it. Read its selected/total count and lane lines; the subset is an early filter. Its `<prefix>-precheck-*` artifacts, `mode=precheck` line and `PRECHECK_DONE` final line distinguish it from the full run. The pre-check is not a PR Gates row; the full run is binding evidence. Give the full run its own fresh prefix.

For the full verification round, pin full `mainTip`, `mergeBase`, `head` with `node .agents/skills/mado-verify/scripts/verification-range.mjs resolve --worktree <worktree> --head <head-sha>` before suite selection. Pass `mainTip` as owner-gates' fourth argument and to Hosted `app-facing --main-tip`, pass `mergeBase` as Hosted `--base`, and copy both into the ordinary evidence input (`base` remains `mergeBase`). Hosted preaudit may start before local gates finish. A new head or rebase starts a new round.

Follow `.agents/skills/mado-verify/SKILL.md` step 1: a clean worktree at the committed head, `git diff --check`, then
this branch's `.agents/skills/mado-delegator/scripts/owner-gates.sh --role implementer <worktree> <head-sha> <prefix>` (Swift, coverage,
xcodegen, unsigned build, the full App tests when the change is App-facing, node, ledger, diff check, design). Known
flakes: only the two-rerun procedure in step 1. Set `MADO_GATES_OUT=<your pane directory>` so your logs stay out of the
delegator's directory; `<prefix>` is a bare name (no `/`), and every rerun takes a new prefix (`<prefix>-a2`): the script
refuses to overwrite an earlier run's files. Paste the summary lines and decisive log lines in the handoff. Only
the heavy job itself goes under `scripts/heavy-lock.sh`, one command per call, in the foreground.

## Verify (mado-verify) — mandatory, keep this section in every brief
- Claude runs `/mado-verify`; Codex and Kimi follow `.agents/skills/mado-verify/SKILL.md` step by step.
- Run it on the final head of the first handoff **and, in its shorter form, on the final head of every fix round**; a new
  commit needs a new evidence comment and record (`.build/mado-verify/<head>.json`). In a fix round (#1275) you run
  `git diff --check`, the precheck, the affected App tests and `design:check` when it applies; the delegator runs the full
  owner-gates on that head and writes the comment and record. Name what you ran and write `full gates: delegator`.
- The first handoff names the evidence comment URL and the full head SHA it covers; a fix-round handoff names the head SHA. The delegator checks both with
  `node .agents/skills/mado-verify/scripts/evidence.mjs check --head <sha> --issue <n> --worktree <wt>` before audit and before
  merge; a failed check returns the item to you.

## Device smoke (implementer smoke, not validation) — only if the brief needs it
`pgrep -x Mado` first; never kill a Mado you didn't start; `~/Applications/Mado.app` is off limits; no
pre-granting, no container/store edits, no system settings; list root IDs you leave behind.

## Commits
`<type>(<scope>): <summary>`; body names #<n>, <WP>, ledger IDs; trailer `Implemented-by: <implementer>`; one WI per
commit. Generate this commit's receipt trailer with `node scripts/tdd/red-receipt-trailer.mjs --id <receipt-ID>`
and paste each generated `Red-Receipt:` line into the implementation commit (repeat for each relied-on ID).
Compile stubs: their own earlier commit with `Stub-For: <receipt-ID>` (see Test-first).
The script refuses unverified receipts; verify first. A BROKEN receipt means re-recording under a new ID after
resolving and explaining the changed specification; never commit BROKEN evidence. Stage named paths only.
No push, PR, branch switch/deletion, `rm -r`, other worktrees (your pane home included).

## Handoff
Done when: the handoff includes the mado-verify evidence comment URL and the exact final head SHA it covers (see Verify).
`~/.mado/herdr/<implementer>/<item>-handoff.md`: design; AC table (AC → proving test); RED/GREEN or receipts;
RED separation row (the owner-gates `tdd-separation=` line, waiver ids, exceptions and any replay);
changed existing assertions; gates output; `git diff --stat origin/main..HEAD`; production lines per target; NOT
VERIFIED list; open questions. Reply DONE with the path.

## Open questions (defaults)
- OQ-1 … default: … — Follow each default; if WI-0 or the code contradicts one, stop and report.
