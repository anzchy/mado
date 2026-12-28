# Fix brief template

Findings come from the final agy report (stage 2, `dispatch-agy-audit.sh --check` exit 0), not from the stage-1
reports: copy its CONFIRMED and new findings with the severity it gives. The delegator does not re-judge, merge or
re-rank them. A confirm round runs the same three stages: `dispatch-audit.sh` to gpt-auditor and opus-auditor, then
`dispatch-agy-audit.sh` for the final confirm report.

```
# <item> fix round <k> (final agy-auditor report <round>-agy<n>, delegator <date>)<. One round, no confirm round (no C/H).>

<If the implementer's context was reset: "Your context was reset. Read your handoff … and the brief … first.">
Branch <branch> @ <head7>, in the task worktree ~/Documents/mac-app/picsee-wt/<issue>-<slug> (the fix round continues there; the delegator re-runs mark-target.mjs for the new Report-Task). <Step 0: rebase onto origin/main — expected conflicts only in xcstrings / ledger md /
ledger html (regenerate); never pipe git rebase; a conflict elsewhere: stop and report.> Reports (unblinded for you):
~/.mado/herdr/gpt-auditor/<item>-r1.md and ~/.mado/herdr/opus-auditor/<item>-r1.md; the findings below come from the
final report ~/.picsee/herdr/agy-auditor/reports/<round>-agy<n>.md.

## Must fix (blocking; confirm round follows)
F1 [High] <one-paragraph trace> Fix: <direction, not code>. Tests: <continuation-gated / deterministic cases>.
<If a fenced file is needed: stop and ask.>

## One Medium round (no confirm for these)
- <finding>: <fix direction>

## Cheap Lows
- <…>

## Still open (do not fix)
<list>

Pattern sweep (#916): for each finding, before handoff grep the whole change (`git diff origin/main...HEAD`, every
file the branch touches, both languages) for the same pattern, fix every instance, and list each grep command with its
hit count and the instances fixed in the handoff. Why: PR #909's fix-round briefs fixed one instance, not the pattern.

Gates in a fix round (#1275): `git diff --check`, the precheck, the App tests <named filter> and `npm run design:check` <or: n/a>.
No full owner-gates run: the delegator runs it on your final head. RED receipts / pasted RED per behavioural fix (ids <item>-FIX<k>-WI-n), each recorded on a clean
committed tree (stubs in their own `Stub-For:` commit; the `tdd-separation=` line in the handoff). Commit per fix with Refs #<n>
and Implemented-by: <implementer>. Rerun mado-verify in its fix-round form (Claude `/mado-verify`, Codex `.agents/skills/mado-verify/SKILL.md`,
"Fix rounds") on the final fix head; the delegator posts the new evidence and its comment URL. <For a hosted-only failure: the hosted run's `.build/layout-evidence/`
record and the `layout-metrics-fingerprint:` line are in the brief; a fix for a hosted-only failure is not audit-ready
until the delegator's `hosted-preaudit.mjs dispatch` on the fix head prints GREEN with `retried=no`; a local pass is not its RED/GREEN.> Update the handoff with "Fix round <k>", what you ran,
`full gates: delegator` and the full head SHA. Do not push.
```

# Confirm request template

```
# Confirm round <k>: #<n> <item>. Fresh context.

Read `~/.mado/herdr/delegator/audit-brief.md` first: the confirm-phase read barrier and the scratch-isolation rule.

- Item <item>, tier <tier>. <Rebased onto <sha7> before fixing; rebased round-one head <sha7>.> Branch `<branch>` @
  <head7>, worktree <path>. Full range <base>..<head7>. Fix diff <r1head>..<head7>.

## Findings in scope (final agy-auditor report)
- **F1 [High]** (<who raised it>) <restated finding>. Requested: <fix>. <Approved fenced hunks.>
- Medium fixes (judged here only for regressions): <list>
Still open (do not re-judge): <list>.

Your own earlier report: ~/.mado/herdr/<auditor>/<item>-r1.md. Fix brief: <path>. Handoff `Fix round <k>`: <path>.

## Scope
- each finding above: CLOSED / PARTIAL / OPEN with evidence;
- any Critical or High that the fix diff or the rebase introduced, exposed or worsened.

<test-run paragraph as in the audit request, per auditor>
Write ~/.mado/herdr/<auditor>/<item>-confirm.md and end with the VERDICT / COUNT block.
Write exactly one COUNT line in the format `COUNT     C<n> H<n> M<n> L<n>   BLOCKING C<n> H<n>` (spaces may be collapsed); write nothing after that line.
```

For the auditor who did NOT raise a High, say so: "raised by the other auditor; you did not raise it — judge it fresh".
