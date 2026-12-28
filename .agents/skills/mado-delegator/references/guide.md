# Delegator guide (Mado herdr roster) — full reference

This is the long reference behind `SKILL.md`. Paths to helpers are under `.agents/skills/mado-delegator/scripts/`.

For the agent that takes over **mado-delegator**: Claude Code, Codex or anything else that can run a shell. It
describes how the roster has actually been run on the Mac mini since 2026-10-22. AGENTS.md, the feature ledger,
`docs/agents/doc-gardening.md`, `docs/agents/audit-dimensions.md` and the roster plan
(`docs/plans/20261021-herdr-roster-migration-plan.md`) stay authoritative. Where this guide disagrees with them,
they win and this guide needs fixing.

Paths outside the repo are written with `~`. Machine-local state (briefs, reports, run evidence) lives under
`~/.mado/` and is **never committed**.

---

## 1. The role in one page

The delegator turns the development plan into merged, audited, device-verified work. It **does not write product
code**. Code goes to implementers, verdicts come from auditors, and the ledger is checked by the doc gardener.
The delegator itself:

1. Plans the next work packages (WPs) and files GitHub issues (`gh issue create`).
2. Writes the **brief** for an implementer, dispatches it and answers scope questions.
3. Writes **audit requests** and dispatches the independent roster auditor with fresh context.
4. Writes fix briefs and decides between a confirm round and Still open.
5. Rebases, reruns the gates itself, opens the PR and merges it with
   `gh pr merge --rebase` once CI is green. Runs the **doc gardener** once a day on main (§5.7).
6. Runs **device validation** on the mini (the macos-device-test skill), writes the record in
   `docs/validation/P*.md`, gardens it and merges it.
7. Keeps the user informed, asks for decisions only when they are genuinely the user's, and records every user
   decision verbatim (commit body, roster plan, handoff log).

For a Mado release, follow [`docs/release/README.md`](../../../../docs/release/README.md): after selecting the exact
release commit and version, ask the owner before dispatching the manual `release.yml` rehearsal with signing secrets.
Read its signed-build verification result before creating or pushing a `mado-v*` tag. The rehearsal does not replace
the tag commit's green `main` CI requirement. Review any `.github/workflows/` diff manually before landing it.

Merge authority, granted by the user: merge without asking when the active audit shows no blocking Critical/High and CI
is green.

---

## 2. Machine, session and roster

- Mac mini (M4, 16 GiB, macOS 26.4, 1920×1080 **@1x**), Xcode 26.6 (17F113) at `/Applications/Xcode.app`.
- **Repo:** main checkout `~/Documents/mac-app/picsee`, plus one worktree per pane under `~/Documents/mac-app/picsee-wt/`.
- **Terminal multiplexer:** [herdr](#3-herdr-cheat-sheet), session `picsee`, workspace `w1`. Pane IDs are stable
  (`w1:p1` …) until a pane is closed.
- The mdpro project shares the machine (tmux `dtrack`, its own delegator). **Never touch mdpro**: never drive its
  tmux beyond what the remote-ssh skill allows, and never edit its files. Coordinate with mdpro-delegator only
  about the shared heavy lock.

| Pane | Name | Agent / model | Worktree | Role |
|---|---|---|---|---|
| w1:p1 | mado-delegator | Claude Code, Opus (or you) | main checkout | delegator |
| w1:pA | gpt-imple-2 | Codex `gpt-6-sol`, effort `medium` | `picsee-wt/gpt-imple-2` | Medium/High implementer |
| w1:p5 | gpt-auditor | Codex `gpt-6-astra`, reasoning high (paused the morning of 2026-10-25, restored the same afternoon) | `picsee-wt/gpt-auditor` (detached) | blind auditor (with opus-auditor) |
| w1:p6 | opus-auditor | Claude Code, `--agent mado-opus-auditor --model opus` | `picsee-wt/opus-auditor` (detached) | blind auditor (with gpt-auditor) |
| w1:p9 | opus-imple-1 | Claude Code, Opus | `picsee-wt/opus-imple-1` | Medium/High implementer |
| w1:pF | agy-auditor | agy (Antigravity CLI), model `gemini-4-neon-medium`, effort medium | `picsee-wt/agy-auditor` | auditor (stage 2) |

Each agent has its own tab. **Closed, do not dispatch:** gpt-imple-1, gpt-imple-3, gpt-perf-review and opus-imple-2
(owner, 2026-12-26, #1242; their worktrees and transcripts are kept), and kimi-imple-1 (2026-11-01).

**Slots:** at most two Medium/High implementation items in flight at once. The active implementers are gpt-imple-2 and
opus-imple-1.

**Panes that are too small.** A pane split down to 2–3 rows leaves `herdr pane read` empty and makes
`reset.sh` report `FAIL … no context line after 30s` (or the configured timeout) even if the reset worked. Run `herdr pane zoom <pane>` to resize, then read again.

---

## 3. herdr cheat sheet

```sh
herdr pane list                               # all panes, agent kind, status, cwd
herdr pane read w1:pA | tail -30              # visible screen
herdr pane zoom w1:pA                         # toggle zoom (fixes tiny panes)
herdr pane send-text w1:p6 '/clear'           # type text…
herdr pane send-keys w1:p6 Enter              # …and submit it (send-text alone does not submit)
herdr pane send-keys w1:pA Escape             # interrupt a Codex turn (context is kept)
herdr pane send-keys w1:pA shift+left         # open a pending Codex sub-agent question ("? 1 question ⇧← to answer")
herdr pane split w1:pA --direction down       # new pane; returns its pane_id
herdr agent start <name> --kind <codex|claude|kimi> --pane <id> -- <agent args>
herdr agent prompt <name> '<text>'            # send a whole prompt to a named agent
herdr agent get <name>                        # JSON incl. agent_status
```

Queueing a follow-up while a Codex agent works: `send-text`, then `send-keys Tab` twice.

### 3.1 Keep the delegator's context small

Measured from the session logs on 2026-10-27 (echo-sleuth recall over this project):

| Delegator session | API turns | Input tokens incl. cache reads | Context per turn, median / p90 |
|---|---|---|---|
| 10-25 to 10-27 | 1,553 | about 649M | 393k / 740k |
| 10-22 to 10-25 | 1,786 | about 744M | 396k / 741k |

That is about 85% of all Claude tokens in the project; every opus-auditor and opus-imple-1 session together came to
about 245M (summed estimate). In the 10-25 to 10-27 session alone, status reads drove much of it: 131 listener events,
726 `herdr` calls, 562 `tail` and 407 `cat` calls. Across both sessions, 81 tool results over 30k characters (mostly
base64 screenshots of 230–630k characters each) stayed in context after they were read.

| Instead of | Do |
|---|---|
| Driving a device run and reading screenshots yourself | Brief a fresh subagent (not a fork, which inherits your whole context): run ID, build SHA, recipe, GUI-lock and cleanup rules, verdict format. It returns the verdict table and evidence paths under `~/.mado/device-runs/`. Open a PNG only to settle a disputed finding. |
| `cat` of a report, handoff or log | `grep -n 'VERDICT\|COUNT\|^  [CHML][0-9]'` for reports, the result line for logs; read the full file only for a finding you act on |
| Polling panes or `gh pr checks` in your turn | listener events; `gh pr checks --watch` in the background; `scripts/owner-gates.sh` as a `run_in_background` job with a summary file (see the rerun rule below) |
| Re-reading the same brief or handoff after each event | note the facts you need in the handoff log once; read the diff of a file, not the file |
| Carrying a finished item's detail forward | at each item boundary (merge, pause, user decision) update the handoff log, then tell the user if it is a good moment for `/compact` |

### Status is unreliable for Codex

herdr's `agent_status` can be stale for Codex. For a Codex task with a unique report, use the report-aware
listener mode below. It requires both a fresh report with exactly one `Report-Task: <task ID>` line and
`herdr` idle/done; a scrolled
pane showing old activity cannot prevent detection. The older screen poller remains available for tasks without a
report. Run
`.agents/skills/mado-delegator/scripts/poll-idle.sh <agent> [interval] [max_min]` in the background. It prints
`<agent> idle|question <time>`, using these rules:

- A question screen ("to answer", "enter submit") exits immediately.
- Codex is busy while the screen shows "esc to interrupt", and idle when "Worked for …" appears near the bottom.
  Two idle reads in a row are required.
- An empty screen falls back to herdr status.
- For Claude panes, herdr status is reliable.

For **Kimi** (and Claude panes), herdr status is reliable (`working` → `idle`/`done`). The shipped adapter is
`poll-handoff.sh`; give the listener a unique round marker when the report file is reused.

Don't grep a Kimi screen for words like "permission"; that produced a false "question" once.

### Durable listener notification

Starting a bare poller is not enough: it can finish after the delegator's shell or turn exits and leave only a local
log. Immediately after every implementation, fix, audit or confirm dispatch, start the attached listener. **Choose
the active delegator host explicitly for each new event**; this is independent of the implementer/auditor model and
does not restore the paused `gpt-auditor`.

- **Codex delegator:** use `--route codex-thread --thread '<current CODEX_THREAD_ID>'`. Copy the UUID from the
  current delegator process; if unavailable, verify the active thread against Codex's local session state. Never
  infer it from cached `herdr agent_session`, which has pointed at a stale, wrong session. A legacy `--thread`-only
  event remains a schema-1 Codex route and is neither rewritten nor retargeted.
- **Claude/Opus delegator:** before inspecting the pane, run `$SK/scripts/gui-lock.sh status`. Read a fresh
  `herdr pane list` and copy the delegator pane's `pane_id`, `terminal_id`, and absolute repo `cwd` into
  `--route claude-pane --pane ... --terminal-id ... --cwd ...`. Copy the **literal absolute cwd spelling** from
  herdr, including any symlink alias; registration and preflight compare that spelling exactly. The listener checks
  a fresh pane-list envelope before delivery: exactly one pane must match, report `agent: claude`, and have the same
  terminal ID, `cwd`, and `foreground_cwd`. It writes the full notice to
  `~/.mado/herdr/delegator/listeners/<event>/notification.txt`, then sends only
  `: MADO_LISTENER_EVENT_<event>` through `herdr pane run` (text plus Enter). In a shell, `:` is a no-op and the
  event ID contains no shell metacharacters. It checks pane identity again after an observed herdr success. This
  prevents a changed pane observed by either check from getting a success receipt; it does not bind the send to a
  terminal or session. Do not reuse an old target after a Claude restart.

  **Hold while the user types (#154).** After the identity check, the listener reads
  `herdr pane read <pane> --source visible --format ansi` and sends only when the Claude input box is
  **empty**. The box is the text between the last two full-width `─` rule lines (the top one may end in
  ` <label> ─`); its first line must start with `❯`. Text drawn dim (SGR 2) is Claude's grey prompt suggestion and
  does not count; any other non-blank character in the box, including continuation lines and a
  `[Pasted text …]` placeholder, is **typing**. Dim counts only for SGR encodings the parser recognises in full
  (`;` parameters, 38/48/58 colours in `;` or ITU `:` form, 0/00/22 resets, the neutral attribute and colour
  codes); any other SGR (unknown code, unpaired colour, other colon sub-parameters, private marker,
  intermediate byte) ends dim, so the text after it is **typing**, never empty. When the last line drawn is a
  selection-dialog footer (`Enter to select · … · Esc to cancel` or `Enter to confirm · Esc to cancel`: an
  AskUserQuestion or folder-trust dialog, Claude Code 2.1.310) and a selection cursor (`❯ 1. Red`, `❯ No, exit`)
  sits between the rule that opens the dialog and that footer, the input is **dialog**, held like typing; a lone
  footer-like line without that structure (for example quoted in a reply with the box scrolled away) is
  **unknown**. No box, a
  different prompt glyph (`!` shell mode), a pane too short to show the box, or a scrolled-up viewport is
  **unknown** and is held like typing.

  **Unreadable and dialog screens (#157).** The overnight `unknown` of 2026-10-25 was the delegator sitting in an
  AskUserQuestion dialog (opened 16:44Z, answered the next morning), which is now read as `dialog`. Idle screens
  captured on 2026-10-26 (fresh session, long last reply, after a dismissed dialog, the delegator with a grey
  suggestion) all read `empty`; they are the offline fixtures in `scripts/fixtures/claude-screens/`. The first
  `unknown` read of each run is saved to `<event>/input-snapshot.ansi` (the last 64 KiB, in UTF-8 bytes, of the raw
  ANSI read) and `<event>/input-snapshot.json` (input, pane, UTC time, at most the last 200 plain lines, rule
  indexes, the box lines among them; lines are dropped from the top until the file is at most 64 KiB), overwritten
  by the next run. They hold only what the pane showed, which may include conversation text and paths. Reads
  classified `typing` or `dialog` are not saved, but text typed into a box the parser cannot read (`!` shell mode,
  another glyph, a box that does not parse) is `unknown`, so it is saved. After `--attention-after-seconds`
  (default 600) of `dialog` or `unknown`,
  the worker appends one line to `attention.log` beside the listeners directory
  (`~/.mado/herdr/delegator/attention.log`: UTC time, event, input, held time, pane, event directory), once per
  run, and from then on writes `attention: true` into every `status.json` write of that run. Read the new lines of
  that log at each turn; answering the dialog lets the held send go through. Typing gets no line: a person is at
  the box. Limit: when the dialog is in the delegator's own pane (the #157 case), nobody reads the log until the
  user answers it, and by then the held send goes through within a minute; the line helps after a give-up or for
  another pane, not as a way to reach the user during the dialog.

  When that read is empty, the listener writes `delivery-uncertain`, reads the box once more (the **gate read**)
  and runs `herdr pane run` straight after it only if the gate read is also empty; otherwise it returns to the
  hold, nothing sent. A failed list or read is a preflight failure (bounded attempts). While held, `status.json`
  is `waiting-user-typing` with `input` (`typing`/`dialog`/`unknown`) and `deferred_seconds`, the real elapsed time on a
  monotonic clock since the box was first seen non-empty, including herdr call time; the listener re-checks
  identity and the box every `--typing-retry-seconds` (default 5, the last sleep capped to the deadline)
  without using a delivery attempt and never sends keys, clears or edits the user's text. After
  `--typing-defer-seconds` (default 900) the state becomes `deferred-user-typing` (`retrying: true`) and the
  worker keeps re-checking at least 60 s apart, or the configured `--typing-retry-seconds` if longer, until
  `--typing-give-up-seconds` (default the larger of 14400 and the defer time); then it records `deferred-user-typing` with `retrying: false` and exits without sending: no
  receipt, `poll-result.json` and `notification.txt` kept. A send that was held adds a `Send held <n>s …` line
  to `notification.txt`.

  Run `listen-notify.py status` (same `--state-root`) at each loop and before ending a turn: it prints one line
  per undelivered event and exits 3 when any line is `attention` (`deferred-user-typing`, `delivery-uncertain`,
  `delivery-failed`, `launch-failed`, a `status.json` with `attention: true` or that is not a JSON object
  (`state=invalid`), or a worker
  that is stopped or `foreign` — a stale pid now owned by another user's process), or an open heavy-lock
  lock-age alert (`attention lock-alert <id> …`, from `lock-alerts/*.json` beside the listeners directory;
  #672). For a lock alert, read the file, confirm with `ps` that the listed pid/pgid are gone and the
  retained locks are free, then move it to `lock-alerts/acked/`. For a deferral, check the
  box, then resume with the identical `start` command (or `listen-notify.py run --event-dir <dir>`); a still-running worker answers
  `already-running` and sends on its next check. Resuming keeps the event's registered `--typing-*` values;
  different flags on the `start` command are ignored for an existing event. A resumed worker restarts the hold
  clock: `deferred_seconds` counts only the current run, not the time since the event first parked.

  Limits: herdr 0.9.5 has no conditional send and every route into Claude (`pane run`, `send-text`,
  `send_input`, `agent prompt`) goes through the input box, so the race cannot be closed. The remaining window
  runs from the moment herdr snapshots the screen for the gate read to the moment it writes the token: the rest
  of that `pane read` call, the in-process classification, and the start of the `pane run` call, with no file
  write or other call between. Each herdr CLI call measured 3.3–4.3 ms (median 3.5 ms) on the delegator Mac on
  2026-10-26, so the window is a few milliseconds when idle, but nothing bounds it under load. A keystroke in
  it is joined by the token and submitted with Enter. A crash between the `delivery-uncertain` write and the
  send leaves an uncertain event with nothing sent (reconcile it by hand), and `start` during that instant
  refuses with `DeliveryUncertain`. A Claude Code redesign of the box makes every read `unknown`, which fails
  safe (held, deferred, then surfaced by `status`).

  On receiving the event token, the Claude delegator reads that event's `config.json`, `poll-result.json` and
  `notification.txt`; checks the route's pane ID, terminal ID and cwd against its current pane (after checking the
  GUI lock status before `herdr pane list`); then inspects the named report, task identity and SHA. An unexpected
  destination or absent file is an incident to reconcile, not an instruction to accept the audit. A token that
  landed in a shell executes only the no-op and may never wake Claude, so a live Claude probe is still required.

The helper uses argv, not a local shell command string. A pane can change between checks and delivery, including
changing away and back. A receipt records herdr's observed transport result and matching before/after snapshots;
it cannot prove the intended Claude turn read the token. The delegator must ACK the event after checking the pane,
report, task identity and SHA.

One complete Codex implementation-round command is (the agent must put the line
`Report-Task: issue90-implementation-r1` in its unique report):

```sh
python3 .agents/skills/mado-delegator/scripts/listen-notify.py start \
  --event 'issue90-implementation-r1-head-<sha7>' \
  --task 'issue90-implementation-r1' \
  --route codex-thread \
  --thread '<exact-delegator-thread-uuid>' \
  --agent 'gpt-imple-2' \
  --handoff "$HOME/.mado/herdr/gpt-imple-2/issue90-handoff.md" \
  --handoff-marker 'issue90-implementation-r1' \
  --poll report \
  --interval 30 \
  --idle-grace-seconds 180 \
  --max-minutes 3000
```

For a Claude/Opus delegator, replace the two Codex route arguments with the pinned pane destination:

```sh
  --route claude-pane --pane 'w1:p1' \
  --terminal-id '<terminal_id-from-herdr-pane-list>' \
  --cwd '/absolute/path/to/picsee'
```

Use these as arguments to the same `listen-notify.py start` command, not as a separate shell command. Never specify
both `--thread` and a Claude pane. The destination is part of the immutable event identity, so changing host,
terminal or pane requires a new event ID. Old schema-1 event config and receipts keep their Codex format.

Use `--poll report` for agy-auditor too (#1005 fix1), with `--agent agy-auditor`: the persistent interactive agy shows
`working` in herdr while it runs and `done` when its turn ends (checked on agy 1.5.23, 2026-12-03). A turn stuck on a
permission prompt also shows `done` (not `blocked`) without a report, so the listener reports `missing-handoff` after
the idle grace rather than waiting for the timeout. The file-only report mode (the report file alone, no herdr)
stays for a run without herdr status; the agy-auditor pane does not use it.

Use `--poll handoff` for Kimi/Claude and add `--handoff-marker '## Fix round 1'` when a report is appended or
reused. `--poll idle` remains available where no unique report can be required. Report mode checks the expected
file's modification time against listener registration and requires exactly one line formatted
`Report-Task: <task ID>`, with the whole ID equal to both non-empty `--task` and `--handoff-marker`.
`Report-Task: issue90-r10` does not identify `issue90-r1`; duplicate identity lines are stale evidence.
It completes only on fresh report plus idle/done. If idle/done persists without a fresh report for the configured
grace period, it queues `missing-handoff` for reconciliation. A blocked status queues immediately. Working with
an old report stays pending until a status change or the bounded deadline. Neither idle nor a report alone means
acceptance. Every dispatch or rearm gets a new `--event` and matching `--task`; include the round and expected head or
other unique token. Reusing an event with a different agent, task, destination, poll argv or report path is rejected.

The start command detaches a new process session, so it survives the parent shell and agent turn. Runtime state is
under `~/.mado/herdr/delegator/listeners/<event>/`: `config.json`, `pid`, `listener.log`, `status.json`,
`poll-result.json`, and, only after accepted Codex queue or Claude pane delivery, `queue-receipt.json`. Claude events
also retain `notification.txt`; the token points to that event directory. The receipt filename is retained for
compatibility; new receipts identify the selected destination. The shipped pollers
have a listener-enforced overall deadline of `--max-minutes` plus one poll interval and 10 seconds. If a poller
hangs inside `herdr`, the listener terminates its private poller process group, records `timeout` in
`poll-result.json`, and continues to queue a **needs inspection** message. The private group leader remains alive
until cleanup after either a normal poller exit or a deadline, so a poller cannot leave a same-group child running after
its result is recorded; failed cleanup records a poll error for inspection. Codex queue delivery and Claude
preflight use finite 30-second attempts and bounded exponential backoff; a Claude send itself is attempted once.
No heavy lock is taken. A nonzero poller exit, timeout, blocker,
question, `missing-handoff`, or missing/stale report is still queued as **needs inspection** and is never labelled
successful or accepted.

Inspect `status.json` and `poll-result.json` first. For Claude, this installed herdr version was observed to return
exit 0 with **empty stdout/stderr** after `pane run` delivered text plus Enter to a scratch shell pane; missing pane
returned exit 1 with JSON error. The listener accepts only that observed success shape and requires the post-send
pane check. Any timeout, nonempty unknown success, error or post-send identity change is `delivery-uncertain` with
no receipt. It is never automatically replayed: inspect the pane and event, then use a new event ID only after
manual reconciliation. Preflight failures happen before any send and may retry within the configured bound;
`deferred-user-typing` is also a no-send state and may be resumed.

A `queue-receipt.json` proves only transport acceptance under those limits; it is
not the delegator's ACK and poll completion is not audit acceptance. Before relying on a new host or environment,
run one user-authorized probe event, confirm the exact Codex thread or Claude pane visibly receives it, ACK it there,
and then continue the real work. Do not make the helper accept an audit, merge, or advance a lifecycle unattended.

Failed Codex delivery keeps the poll result and can be retried with the identical command; repeats after a receipt
do not queue again. Claude retries only failures before `pane run`; it persists `delivery-uncertain` **before**
entering the send so even a crash before receipt blocks replay of that event. Registration and delivery are
serialized per event without holding a duplicate lock through the long poll. Codex still has an at-least-once edge
if its queue accepts input but the listener crashes before its receipt. A Claude send may have succeeded even when
no receipt exists; do not treat the absence as permission to resend. Event IDs and message labels support manual
deduplication, not exactly-once transport.

This helper is available after its reviewed change lands; it does not migrate or stop listeners already running, and
it does not provide unattended acceptance or merge safeguards. When a real operating failure is demonstrated, fix
the narrow instruction or attachment and add a reproducing behavioral test in a reviewed PR instead of keeping the
repair only under `~/.mado/`.

---

## 4. Starting and resetting agents (fresh context per item)

Every new work item starts in a **fresh conversation**. Fix rounds for the same item may continue in the same
conversation, but reset it if its context is above ~80%; the fix brief must then list what to read first.

| Agent | Reset | Notes |
|---|---|---|
| Codex (p2–p5) | `.agents/skills/mado-delegator/scripts/start-fresh-codex.sh <pane> <name> --cwd <worktree> [--screen-cwd <screen-worktree>] --prompt '<task prompt>'` | The helper types `/new`, waits until the current composer shows it, presses Enter, and retries Enter once if the slash-command popup still holds `/new`. If startup fails with only `/new` in the current composer, it clears that line. It then waits for the directory dialog or a fresh empty Codex prompt, explicitly chooses option 1 (current Git worktree) if shown, restores and checks the agent and pane names, then sends the prompt. It succeeds only after `herdr agent list` reports `working`; an idle agent with a still-empty prompt gets one retry, while a submitted prompt fails without duplication. `--cwd` checks the agent-list cwd; `--screen-cwd`, when supplied, separately checks the screen cwd. Without it, both must match `--cwd`. Use `prompt-and-confirm <pane> <name> --cwd <worktree> [--screen-cwd <screen-worktree>] '<task prompt>'` for an already fresh idle session. **Implementers (#901):** `--cwd <pane-home> --task-worktree <picsee-wt/<issue>-<slug>>`. The Codex pane keeps running in its pane home (agent-list cwd, role overlay, `-s danger-full-access`, so it can write the task worktree) and the prompt names the task worktree; the helper checks that the task worktree is a separate `<issue>-<slug>` worktree root named in the prompt, and refuses an implementer (`*-imple-*`) whose `--cwd` is a pane home without `--task-worktree`, before it touches the pane. Chosen over relaunching Codex in each task worktree, which would need a scripted `/quit` and `herdr agent start` per task and loses the pane name (2026-11-25 failure: "pane cwd … != expected"). An implementer you did relaunch inside its task worktree passes `--cwd <task-worktree>` alone. For fresh gpt-auditor and Codex implementer dispatch, use this helper instead of `reset.sh` plus a separate `herdr agent prompt`. |
| opus-auditor (p6) | `herdr pane send-text w1:p6 '/clear'` + `send-keys Enter`; the footer must show `Context 0%` | Start: `herdr agent start opus-auditor --kind claude --pane w1:p6 -- --agent mado-opus-auditor --model opus --dangerously-skip-permissions`. `/clear` does not reload the agent file: after a change to it lands, move `picsee-wt/opus-auditor` to the new main and restart the pane. Network drops show `ECONNRESET` retries; if a turn ends "Interrupted", prompt it to resume the same request. |
| gpt-auditor (p5) | No requests while paused | Only an explicit user restoration reactivates it; a Codex quota reset does not. |
| kimi-imple-1 (p7), **retired 2026-11-01, do not dispatch** | type `/new`, Enter; the status bar must show `context: 0%` | Start: `herdr agent start kimi-imple-1 --kind kimi --pane w1:p7 -- --yolo -m kimi-code/k3.1-pro`. Effort comes from `~/.kimi-code/config.toml` (`[models."kimi-code/k3.1-pro"] default_effort = "high"`). The status bar must read `K3.1 Pro thinking: high`. The first run in a new folder asks "Trust this folder?". Kimi lives in `~/.kimi-code/bin`, which `.zshrc` puts on PATH; a non-login shell may not find `kimi`. |

To create a **new implementer pane**:

1. `git worktree add --detach ~/Documents/mac-app/picsee-wt/<name> origin/main` — the pane home: the pane's identity, its
   dispatch marker and (Codex) its role overlay only. Tasks never run there (one task, one worktree, §5.2).
2. `herdr pane split …`, then `send-text 'cd <worktree>'` + Enter.
3. `herdr agent start <name> --kind … --pane … -- <args>`.
4. Give it a small Low trial task first. Audit it with the active independent auditor and evaluate the agent before
   you trust it with Medium work. Kimi's historical admission used opus-auditor; that is not an active routing rule.

---

## 5. Work item lifecycle

```
plan → issue → brief → dispatch → (scope questions / amendments) → handoff
  → blind audit → verdict → fix round (± confirm) → rebase → gates
  → UI parity capture + independent review (if UI changes) → PR → CI → merge
  → full feature validation → validation record PR → timeline / handoff log
```

Risk tier decides the audits:

| Tier | Typical scope | Audit |
|---|---|---|
| Low | docs, ledger wording, mechanical renames, tiny scripts, Low audit follow-ups | three stages: gpt-auditor and opus-auditor blind and in parallel, then agy-auditor's final report, one round; apply the shared severity policy in §5.5 to every finding |
| Medium | ordinary features, UI states, navigation, scanning | three stages: gpt-auditor and opus-auditor blind and in parallel, then agy-auditor's final report; one fix round for user-visible/AC Mediums, no confirm |
| High | FileAccess/sandbox/bookmarks, entitlements, concurrency core, anything that can lose data or access | three stages: gpt-auditor and opus-auditor blind and in parallel, then agy-auditor's final report; every C/H gets a fresh-context confirm; at most 2 auditor rounds, then the user decides |

Raise the tier if a change touches FileAccess, AccessIntent, the loader, entitlements, Info.plist or signing.
Every tier gets both auditors, at most 2 rounds per item. History: a 2026-10-24 GPT-only override
(「目前opus auditor qouta 不够用了，暂时停用opus-auditor，只由gpt-auditor 来审」) was replaced on the morning of 2026-10-25 by an
Opus-only override (「Opus单审，gpt暂停」). The user lifted that the same afternoon ("audit now has gpt-auditor +
opus-auditor at the same time, audit cap is two"), restoring dual audit. Since 2026-12-03 (#1005) the audit runs in
three stages: the two blind audits, then agy-auditor's synthesis into one final report, then the delegator applies
that report (§5.4). Only the user changes the route; never infer a change from quota availability.

### 5.1 Issue

`gh issue create --title "<WP>: <summary> (<ledger IDs>)" --body-file … --label ready-for-agent`. The body says
what happens today (with evidence), what is wanted, constraints, ledger IDs and tier. For a user decision, quote
the user's words.

### 5.2 Brief (implementer task document)

Put it at `~/.mado/herdr/<implementer>/<item>-brief.md`. Templates that worked:
`~/.mado/herdr/delegator/p1-brief-P1-02.md`, `p2-brief-P2-01.md`, `p2-brief-P2-02.md` (long, for Codex) and
`~/.mado/herdr/kimi-imple-1/issue82-brief.md` (short, for Kimi). A brief contains:

For any UI change, complete the state mapping, pinned design source, native exceptions, and evidence plan in
[`docs/agents/ui-parity-contract.md`](../../../../docs/agents/ui-parity-contract.md) before dispatch. Apply its
signed-device comparison and independent review **before merging the UI PR**. Uncaptured required states are
`NOT VERIFIED` and block merge; name unreachable future-work states `PENDING` with their work package.

1. **Header:** who they are, worktree, exact branch command (`git fetch origin && git switch -c <branch>
   origin/main`), base SHA, issue number, tier and why.
2. **Read first:** `AGENTS.md` (Codex loads it by itself; Kimi does not reliably do so, so tell it explicitly), the
   ledger rows, the plan section, ADRs, relevant validation records.
3. **WI-0, "probe the risky seam first"**, when a High/Medium change rests on an assumption only the device can show
   (for example, can a dragged URL be leased?). Say exactly what to do when the probe can't be run, and when to stop.
4. **Acceptance criteria AC-n,** each tied to ledger rows and testable.
5. **Ownership fences:** "You own, and may edit" and "Not yours". Read the code before you write fences. P1-02 stopped
   twice because the fences left no room for a needed hook. Name shared files and split hunks when two
   implementers run in parallel (see the P2-01/P2-02 briefs). Say "if you need a fenced file, stop and ask".
6. **Test-first process:**
   - Codex: `$tdd-guardian-workflow` (plan → design tests with spec adversary → implement per WI with RED receipts →
     coverage), RED receipt IDs per WI.
   - Kimi (no plugin): "write the tests first, run only them, paste the failing assertion output (not compile errors)
     into the handoff, implement, rerun the same filter, paste GREEN".
7. **Gates** (copy verbatim):
   ```sh
   export PATH=$HOME/.mado/tools/xcodegen/bin:/opt/homebrew/bin:$PATH DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
   scripts/heavy-lock.sh swift test --package-path Packages/MadoKit --enable-code-coverage
   sh scripts/tdd/swift-lcov.sh      # writes coverage/lcov.info; sum LF/LH, FNF/FNH → must be 100% lines and functions
   xcodegen generate
   scripts/heavy-lock.sh xcodebuild build -scheme Mado -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -derivedDataPath .build/dd-ci
   node --test --test-reporter=spec scripts/tdd/*.test.mjs scripts/ledger/*.test.mjs
   node scripts/ledger/build.mjs --check
   ```
8. **Ledger rules:**
   - Only the text after 「限制：」 may change in a behaviour commit.
   - Never raise a row above Partial without a device record.
   - Commit md and html together (`node scripts/ledger/build.mjs`).
   - Never change an acceptance sentence; that is the delegator's separate commit quoting the user.
9. **Commits:** `<type>(<scope>): …`; the body names issue, WP and ledger IDs; trailer `Implemented-by: <name>`;
   stage named paths only; no push, PR, branch deletion, `rm -r`, or touching other worktrees.
10. **Device smoke** (implementer smoke is not validation): `pgrep -x Mado` first. Never kill a Mado it didn't
    start. The user's `~/Applications/Mado.app` is off limits. No pre-granting, no container edits, no system
    settings.
11. **Handoff** at `~/.mado/herdr/<implementer>/<item>-handoff.md`: design, AC table with the test that proves
    each AC, RED/GREEN or receipts, changed existing assertions (before, after, why), gates output, diff stat,
    production line count, open questions, NOT VERIFIED list.
12. **Open questions with defaults,** plus a closing line: "follow each default; if WI-0 or the code contradicts one,
    stop and report".

**One task, one worktree (#901, owner 2026-11-25).** Create the task worktree first:
`git fetch origin && $SK/scripts/new-task-worktree.sh <issue> <slug> --pane-home ~/Documents/mac-app/picsee-wt/<pane> --task <Report-Task> --handoff <absolute-handoff-path> [--branch <type>/<issue>-<slug>] [--codex] --pane <id> --brief <brief>`.
It creates `~/Documents/mac-app/picsee-wt/<issue>-<slug>` and the branch (default `task/<issue>-<slug>`) from `origin/main` (or
`<base>`), installs the implementor role overlay with `--codex`, provisions it (#930 from #942: `npm ci --ignore-scripts`, then
`xcodegen generate`, each under the new worktree's `scripts/heavy-lock.sh` in the foreground, log `.build/provision.log`, so the
first receipt and the first owner-gates preflight find `Mado.xcodeproj` and `node_modules`; when a step fails it writes no
marker and prints the exact two commands), runs `mark-target.mjs` and prints the worktree, branch, marker
and the dispatch line. It refuses an existing path, an existing branch (unless `--existing-branch`, to move a pre-#901 task's
fix round), a base branch with uncommitted changes, a bad issue or slug, and the pane home as the target. A fix round stays in
its task worktree: run `mark-target.mjs` with the new Report-Task (it accepts the same issue and branch, untracked tool files
included, and refuses tracked changes). Rebase, owner-gates, mado-verify and the device smoke use the task worktree; the
cleanup job removes it after merge.

Dispatch a fresh Codex session with a one-line prompt that points at the file, for example
`$SK/scripts/start-fresh-codex.sh w1:pA gpt-imple-2 --cwd ~/Documents/mac-app/picsee-wt/gpt-imple-2 --task-worktree ~/Documents/mac-app/picsee-wt/<issue>-<slug> --prompt 'New task: … Worktree: ~/Documents/mac-app/picsee-wt/<issue>-<slug> … Read and follow ~/.mado/herdr/gpt-imple-2/<brief>.md … Do not push.'`.
After it confirms `working`, start a fresh listener event as described
in [Durable listener notification](#durable-listener-notification).

### 5.3 During implementation

- **Scope stops.** The implementer stops at a fence and proposes a minimal change. If it is reasonable, approve it
  in a file such as `~/.mado/herdr/<impl>/<item>-scope-amendment-<n>.md` (append later amendments), prompt
  "approved, see file", and list it in the audit request.
- **tdd-guardian "FAILED-VERIFICATION, stop with evidence"** is usually a test-fixture mistake (wrong router
  constructor, `/private/var` vs `/var`). Approve the fixture-only fix if no assertion changes. Grant a standing
  allowance for fixture-only stops, disclosed in the handoff.
- **Codex sub-agent questions** block the turn: open them with `shift+left`, pick an option, press Enter.
- **Network stalls** ("Reconnecting… waiting for network" for many minutes): check with `curl -s -o /dev/null -w
  '%{http_code}' https://api.openai.com/v1/models` (401 means reachable). Then `send-keys Escape` and prompt "resume
  where you left off", listing the commits made so far.

### 5.4 Audit requests

Put each request at `~/.mado/herdr/delegator/opus-<item>-audit-r<round>.md` and its report at
`~/.mado/herdr/opus-auditor/opus-<item>-audit-r<round>.md` (exactly one `Report-Task:` line), ending with the VERDICT
block; gpt-auditor's go to `~/.mado/herdr/gpt-auditor/gpt-<item>-…` the same way. Since 2026-10-25 every tier gets
both auditors, blind and in parallel (SKILL.md step 4). Every audit and confirm round goes through
`$SK/scripts/dispatch-audit.sh <round-id> --worktree <wt> --branch <task-branch> --head <sha> --gpt-pane <p> --gpt-cwd <auditor-worktree> [--gpt-screen-cwd <path>] --gpt-request <file> --gpt-report <file> --opus-pane <p> --opus-request <file> --opus-report <file>` (#930): it checks the worktree (`worktree-preconditions.sh`) and that each request names the full head, starts
gpt-auditor through `start-fresh-codex.sh` (/new) and `/clear`s opus-auditor (Context 0% before the prompt), and
records each auditor's acknowledgment (its agent reached `working`) bound to the head in
`~/.mado/herdr/delegator/dispatch/<round-id>-dispatch.json`. Only `dispatched <round-id> @ <head>: gpt-auditor
acknowledged, opus-auditor acknowledged` (exit 0) means the round is out; exit 1 prints one `NOT DONE` line per missing
auditor: fix the cause and rerun with `--only gpt|opus`. A new head starts a new record; acknowledgments never carry over.
Fallback (#1046): when `start-fresh-codex.sh` refuses with the structured `prompts-sent=0` marker (a handled refusal
before any prompt; a signal, traceback or a refusal after a prompt never qualifies), the helper runs
`start-fresh-codex.sh check-fresh` (read-only: idle agent, empty composer, Context 0% fresh session, no dialog, no key
sent) and only when it passes runs `prompt-and-confirm`; the gpt-auditor entry then carries `fallback` with the
original refusal. A failed check keeps today's `NOT DONE` reason.
Report paths (#930, from #941): the helper resolves each report to its real path (`~/.mado` → `~/.picsee`, the Codex
sandbox's only writable root here) and refuses a report outside the writable roots of `~/.codex/config.toml`, under
`/tmp`, in a missing folder or already present. Give the listener the `report: <auditor> <path>` line it prints, not
the `~/.mado` spelling; six reports went to `/tmp` before this rule.

**The three stages** (owner decision 2026-12-03, #1005). Stage 1 is the blind dual audit above. Stage 2:
`$SK/scripts/dispatch-agy-audit.sh <round> --worktree <wt> --branch <b> --head <sha> --base <sha> --agy-pane <wN:pX> [--agy-dir <dir>] [--record-dir <dir>]` sends the persistent agy-auditor pane both stage-1 reports. It refuses (exit 2, nothing written, nothing typed)
until the stage-1 record for this round and head is done and each report is fresh, has exactly one `Report-Task: <round>`
line, one valid COUNT line, a VERDICT and the head.

The agy-auditor pane (w1:pF, home worktree `picsee-wt/agy-auditor`) is a persistent interactive agy, like
gpt-auditor and opus-auditor. Start it once, at the pane's shell prompt, with `$SK/scripts/start-agy-auditor.sh w1:pF`.
The helper fills `references/agy-auditor-permissions.json` with real paths into
`~/.mado/herdr/agy-auditor/agy-auditor-settings.json`, creates `rounds/` and `reports/` there, and runs
`herdr agent start agy-auditor --kind agy --pane w1:pF --timeout 120000 -- --model gemini-4-neon-medium --effort medium --settings <that file>`.
The list applies to the whole session: read `rounds/`, write `reports/`, and deny (no prompt) every command, URL,
download and MCP call and writes to `rounds/`, the pane workspace and the roots that never hold a report: the
`picsee-wt` parent (every task worktree), the main checkout, `<mado>/herdr/delegator` (the dispatch records `--check`
trusts) and the settings file itself. agy matches rules against real paths, so the helper never writes the `~/.mado`
symlink spelling. Interactive agy asks on any other action and waits: its permission prompt highlights Yes, so Enter
or a typed 1 approves it. Restart the pane with the helper after any change to the
template, and never with the skip-permissions flag. A mode in the footer (`auto`, `accept-edits`, `plan`, from
Shift+Tab) lifts the list: Shift+Tab back until the footer shows only the model.

Before anything is written the dispatcher checks the pane (read-only): an agy agent, idle or done, named agy-auditor
(a lost name is restored with `herdr agent rename`), running with exactly the start helper's argv (`agy --model <m>
--effort <e> --settings <file>`, nothing more) and that settings file's content the filled list, a viewport of at least 10 rows (agy cannot draw its input box in a smaller pane; enlarge it with
`herdr pane resize`), no mode in the footer, no permission prompt, an empty input box. It types `/clear`, presses
Enter and refuses when the conversation does not empty. Attempt n then copies every input under
`~/.mado/herdr/agy-auditor/rounds/<round>-agy<n>/`: the filled synthesis request
(`references/templates/agy-synthesis-request.md`), both stage-1 reports and requests, the diff of `base..head`, and
`tree/`, the head's tracked files from `git archive` (no untracked file, no `.git`). The report goes to
`reports/<round>-agy<n>.md`. It types the prompt with `herdr pane send-text`, presses Enter once, and acknowledges
only when herdr shows `working` and the conversation shows the prompt; never `herdr agent prompt`, which presses Enter
whatever the screen shows, and whose `blocked` refusal does not help because herdr shows the file read and write cards
as `done` (only the command card as `blocked`; fix2 probe, agy 1.5.23, herdr 0.9.5). Every keystroke
(typing `/clear`, its Enter, typing the prompt, its Enter) is guarded: right before it the dispatcher reads `herdr
agent get` (idle or done) and then, last, the visible screen, which must show no card and the input box holding
exactly the expected text with only the footer under it (for the `/clear` Enter, the slash menu with `/clear`
highlighted). On a card nothing more is sent: `NOT DONE`, not counted at the `/clear` step, attempt n after it. herdr
has no conditional send, so a card drawn between that read and the keystroke is not caught. That window is at least
one herdr call plus agy's render lag; unbounded under load; it needs agy mid-turn or a human typing, because the
dispatcher sends keys only to a pane it has just seen idle. Operating rule: nobody types or presses keys in the
agy-auditor pane (w1:pF) while a round runs. The owner accepted this residual risk on 2026-12-03 (#1005).
Exit 0 prints `report:` and `report-task: <round>-agy<n>`; attach `--poll report` to them. Exit 1 `NOT DONE`: not
acknowledged (the reason names a card, a prompt that never reached the input box, no `working`, or a write failure
after `/clear`, which is recorded as attempt n so the next run is attempt n+1); read the pane before the retry, which
is refused while agy still works.
agy-auditor marks every finding CONFIRMED, REFUTED or UNVERIFIABLE with its own evidence, sets severity by
`docs/agents/audit-dimensions.md`, adds its own findings and ends with VERDICT, a `STAGE1` line and COUNT.
Stage 3: `$SK/scripts/dispatch-agy-audit.sh <round> --check --head <sha> [--record-dir <dir>]` validates the latest attempt's report and prints `final <round> @ <head7>: <COUNT line>`.
The delegator receives the final report and does not re-judge, merge or re-rank it: the fix and cap rules (§5.5) apply to that COUNT line mechanically. An invalid or missing report prints
`NOT DONE`: retry once with a new `dispatch-agy-audit.sh` run (attempt 2 of 2), then stop and ask the owner. A
stage-1 report is never used instead. A confirm round runs the same three stages.

**opus-auditor runs no builds or tests unless the request asks for a lane re-run** (its agent file). Tell it which owner
gate logs to judge. Neither auditor runs Swift tests; the delegator reruns the gates with `scripts/owner-gates.sh` and
points both at the same summary.

Every request carries:
- item, exact range `base..head`, worktree, commit list, and the note "objects are shared; use git show/diff";
- tier with the reason and the raise-the-tier triggers;
- dimensions D1–D12 and the pointer to `~/.mado/herdr/delegator/audit-brief.md` (blind, read-only, no gh, scratch
  isolation);
- inputs: brief, amendments, handoff ("a claim to test"), evidence dir, receipts command;
- "Judge specifically", 5–10 bullets on the risky points;
- for UI work, "check each design-derived assertion row in the brief against the pinned CSS, on both sides of every
  breakpoint; a missing or constant-only row for a user-visible state is at least Medium";
- for a new implementer, ask the auditor for an "Implementer assessment" paragraph.

Round-one requests are blind: neither auditor sees the other's report or earlier conclusions. For a C/H confirm,
reset each auditor again so the confirmation begins in fresh context, then provide the earlier finding, the final
agy-auditor report, the fix range and the counter-proof inputs required to judge closure.

**Confirm requests** (`opus-<item>-confirm-r<n>.md`; template `p2-02-confirm-gpt.md`) list each finding in scope
with its requested fix, the fix diff range, any rebase, and "Still open (do not re-judge)". They ask for
CLOSED/PARTIAL/OPEN per finding plus any new C/H.

**Challenge mode** (one auditor rules on a finding only the other raised): since #1005 agy-auditor settles disagreements in stage 2 and the delegator sends no challenge on its own; when the owner asks for one, it is available; prefer counter-proof or
a fix, then the fresh-context confirm, inside the 2-round cap.

### 5.5 Applying the verdict and severity policy

A CI flake or test-fix ticket closes only after `.agents/skills/mado-delegator/scripts/main-ci-status.sh --two-green` passes.

- **Critical/High** blocks. Fix round, then a fresh-context confirm round (the same three stages). At most **2 auditor rounds** per
  item: round 1 is the blind audit, round 2 the confirm. If any Critical/High is still open (or newly raised) after
  round 2, do not brief another fix or confirm: report the open findings, their traces and the options to the user, who
  decides whether to continue (user decision 2026-10-25: 「opus auditor 最多2个round，之后如果还有critical/high，交给user来抉择是否继续」).
- **Medium** that is user-visible or breaks an AC: one fix round, no confirm. Other Mediums go to the PR's
  "Still open" and the next Low batch.
- **Low:** fold in only the cheap, obvious ones; the rest go to Still open.

### 5.6 Rebase onto main

Do not start a rebase/verify/gates cycle while main's latest CI run is red; tell the owner. Run
`.agents/skills/mado-delegator/scripts/main-ci-status.sh` first. A PENDING result warns but does not block;
`rebase-ledger.sh --allow-red-main` is an explicit override for a known red main.

Never pipe `git rebase`; check its exit status. Write logs to `$(git rev-parse --git-dir)/rb.log`.

`.agents/skills/mado-delegator/scripts/rebase-ledger.sh [origin/main] [--allow-red-main]` (run inside the PR worktree) automates the two ledger cases below and stops, leaving the rebase in progress, on anything else.

- **Only `docs/feature-ledger.html` conflicts.** Regenerate and continue, in a loop:
  `node scripts/ledger/build.mjs && git add docs/feature-ledger.html && GIT_EDITOR=true git rebase --continue`.
- **`docs/feature-ledger.md` row conflicts.** `.agents/skills/mado-delegator/scripts/resolve_rows.py` does a three-way merge
  by row key and cell (stage 1/2/3). Different cells in one row merge. Same-cell appends merge only at a clause
  boundary: the base ends in `。` or `；`, or the suffix (after spaces) starts with `。`, `；`, `限制：`, or `、`.
  A contained append keeps the longer text; partial overlap, unfinished joins, and rewrites stop with exit 3 and
  base/ours/theirs values. Inspect those three values, resolve the row by hand, regenerate the ledger HTML, then
  stage both ledger files and continue the rebase.
- **States README status-table row conflicts (#733).** `rebase-ledger.sh` sends a conflict in any path listed in
  `.agents/skills/mado-delegator/scripts/rebase-docs-allowlist.txt` (now only
  `design/prototypes/picsee-browser/states/README.md`, table `| 页面 | 不带参数 | 子情况 |`) to
  `.agents/skills/mado-delegator/scripts/resolve_doc_rows.py <path>`. It merges stage 1/2/3 by row key (the first
  cell) and cell: no union, no ours/theirs. Row order is main's, unless only the branch reordered the existing rows;
  then the branch's order is kept. Rows added on the other side go right before their next row in that side's order,
  or at the end. Lines outside the table (the frame) changed on one side only take that side's text. It stops with
  exit 3 (`STOP manual doc row <path>`, markers left) on one cell changed on both sides, a deleted row, a duplicate
  key, the same new key with different text, existing rows reordered differently on both sides, or frame lines
  changed on both sides. Other tables in that file are not allowlisted.
- **Part 3 area-review conflicts.** Use `.agents/skills/mado-delegator/scripts/resolve_part3.py <file>`. It keeps main's row and, reading the merge base
  (`git show :1:docs/feature-ledger.md`), appends the branch's suffix over the base note verbatim, keeping the newer
  review date with its reviewer. A branch that edited base text, a row with no base or mismatched cells stays
  UNRESOLVED for you to merge by hand, so main's notes are never dropped (the old "take theirs" rule silently dropped them on #243, 2026-10-28).
- **Any other conflict** (Swift, `CanvasWindowController`, xcstrings): stop and resolve deliberately, or send it back
  to the implementer.
- The script runs git with `core.commentChar=';'`. The default message cleanup on `--continue` deletes every body
  line that starts with `#`, and implementers often begin bodies with `#<issue> <WP> <ledger IDs>` (2026-10-26: five
  P2-04 commits lost them; three on main lost them for good). For a manual `rebase --continue`, pass the same `-c`.
- After a rebase run `scripts/rebase-verify.sh <old-base> <audited-head> <new-base> <new-head>`. It compares commit
  messages and the full canonical patch, excluding only `docs/feature-ledger.md` and `docs/feature-ledger.html`
  regenerated by `rebase-ledger.sh` and checked by the ledger gate. This includes tests, scripts, workflow/config,
  design, assets and dependency files. It preserves paths, renames, deletions, modes and binary content; only blob IDs
  and hunk line offsets are normalized. An audit verdict covers a patch, not a SHA (a device smoke verdict covers the
  App build inputs instead, see **Device smoke before merge** below):
  Every path that differs from the replay prints as `DIFF <path>`.
  - `CODE same`: the verdicts carry over; run the narrow #772 reuse check below or rerun the gates.
  - `CODE same, DOCS differ` (exit 0; #733, owner 2026-11-16: 「3+5 文档冲突不再作废审计」): the verdicts carry
    over; run the #772 reuse check below or rerun the gates. Only when all hold: every `DIFF` path is in `rebase-docs-allowlist.txt` as read from the
    new base (main's copy, so a branch cannot widen it for its own rebase; when main has none, there is no docs
    verdict: `CODE differ` naming the missing allowlist);
    the code replay without those files matches exactly; each such file's Git mode and type (100644, 100755, 120000)
    replays unchanged; the per-row-key three-way merge (old base, new base, audited head) equals the new head, with
    the order and frame rules above (a frame line changed on one side keeps that side; changed on both sides or only
    in the rebase, it refuses); no ledger acceptance text (怎么确认
    before 「限制：」) changed (`限制：` text may); and upstream changed no other path the branch changed. Otherwise
    the result is `CODE differ` with the reason; upstream code/module overlap prints `UPSTREAM OVERLAP <path>` and
    goes to the two-auditor combination check. Classification never waives a known High: it stays open until fixed
    and confirmed. The allowlist is a repo file; changing it is an audit-rule change, so quote the owner in its header
    and in the PR body. `merge-gate.sh --audited` (#789) runs `rebase-verify.sh` from its own scripts directory (the
    delegator's main checkout), never the PR head's copy, so run merge-gate from main. Both verdicts must be
    rebase-verify's exact `CODE` line: exit 0, exactly one `CODE` line, no trailing text, and the two 40-hex hashes
    equal to merge-gate's own recomputation of the audited patch (old base..audited head) and the candidate patch
    (new base..PR head). For `CODE same, DOCS differ` it also requires:
    - no refusal line (`UPSTREAM OVERLAP`, `DOCS …`, acceptance text, `CODE differ`);
    - at least one `DIFF` path, every one in the allowlist read from main;
    - in the PR body, exactly one `## Gates` section with exactly one `audit` row: status `PASS`, a Source that
      contains `no Critical/High` and names Critical or High nowhere else (any case, with or without a count);
    - exactly one `## Still open` or `### Still open` heading. A label (`Still open:`, `**Still open**`), another
      heading level, a missing or a second Still open refuses. Nothing up to the next heading of the same or a
      higher level, fenced lines included, may name Critical or High as a whole word in any case. This fails
      closed: `High-DPI` or `(no Critical/High)` in Still open also refuses, so write such notes without those words.

    The trusted PR-body lint still needs the literal `CODE same <40-hex>` in the Source of the stale `audit` PASS row.
    For a DOCS-differ carry-forward, keep the row on the audited SHA and write
    `CODE same <audited-40-hex>; …, no Critical/High open`. Quote the actual `CODE same, DOCS differ …` verdict
    elsewhere in the PR text, not in the row. A row that quotes `CODE same, DOCS differ <sha>` fails the lint.
    Anything else is `would-refuse`. A failed lookup (git, the `doc_rows` import, the verifier itself) is
    `would-refuse lookup-failed`, and the override record is still written.
  - `CODE differ` (exit 1): the compared patch changed, so the combination is new. Send both auditors a quick
    combination check of the resolved hunks, then gates; the smoke comes last and follows the App-inputs hash. (2026-10-26: #134 × #108 and P3-10 ×
    #134 combination bugs were caught exactly this way.)
  - `MESSAGES differ` (exit 2): fix the messages before pushing.
  - Empty comparison (exit 4): either range has no compared patch (including ledger-only ranges). There is no
    `CODE same` evidence to carry forward. Inspect both ranges, obtain fresh audit/smoke evidence where applicable,
    and rerun gates including the ledger check before pushing; document any lane that is N/A with its reason.
- To reuse only the old local Swift/lcov results, run `node .agents/skills/mado-verify/scripts/reuse-check.mjs <old-base> <new-base> <old-head> <new-head>`. `RERUN <first path/reason>` requires the full ladder. `REUSE` requires `CODE same`, an allowlisted main movement, unchanged tested-input tree, toolchain and gate policy fingerprints, a green direct old record, and an unchanged allow-list version. Execute the new head's xcodegen, Xcode build, retained App, Node, ledger, diffcheck and design lanes; ledger/design/diffcheck never reuse. Create a new-head linked record and issue comment as described in the mado-verify skill, with Swift/lcov marked `reused from <old head>`. `evidence.mjs check` validates the link. Required GitHub CI on the new head remains binding. Audit carry-over still follows `rebase-verify.sh`; device-smoke carry-over follows the App-inputs hash. #771/merge queue remains open.
  The policy/allow-list comes from **new-base on main**, and the checker requires the same blobs on old-base and both heads. The old Swift/lcov gates must be executed passes; copy their full gate entries and measured key lines into the link. A scope skip or NOT VERIFIED old lane cannot be reused, and ledger/design/diffcheck on the new head cannot be marked skipped. See the mado-verify skill for the record format.
- After a fix round (#1275) your full run is the only local one: the implementer ran the precheck and the affected tests, and you post and record the evidence (mado-verify "Fix rounds").
- Otherwise rerun all gates yourself: `scripts/owner-gates.sh <worktree> <sha> <prefix> [<pinned-mainTip>]`; run it as the harness's background job itself (#930): the Bash tool with `run_in_background: true` and the bare command, no `&`, `nohup` or `setsid` (a trailing `&` died with the calling shell); each heavy lane still takes `scripts/heavy-lock.sh` in the foreground, one at a time; start no other heavy job until the harness reports it finished, then read the summary, which must end with `DONE`. The completed summary prints each lane’s exit code to stdout and the summary file;
  #1210: before selecting suites, resolve `mainTip`, `mergeBase` and `head` as full commit IDs with `verification-range.mjs resolve --worktree <wt> --head <sha>` (or `--main-tip <trusted historical main SHA>` for a replay). Keep that tuple in the handoff. Pass `mainTip` as owner-gates' fourth argument, `mergeBase` as hosted-preaudit `app-facing --base` and `mainTip` as `--main-tip`; these can start independently after the tuple is pinned. Copy `mainTip` and `mergeBase` into the ordinary mado-verify evidence input; `base` remains an alias of `mergeBase`. Recompute the tuple for a new head or rebase. A main snapshot must remain an ancestor of `origin/main`; a mismatched common ancestor is a refusal, never a scope skip.
  #1212 D07: an exact change to `.agents/skills/mado-verify/scripts/app-facing-rules.json` in that pinned range forces local full gates to run the retained App tests and Hosted `app-facing=yes`, including first introduction, deletion, renames and format-only edits. The rule data cannot cancel this trigger. `evidence.mjs record` and `check` reject textual or structured App scope skips for the same range, including linked records. Ordinary docs-only and MadoCore-only changes still skip App by scope. Hosted is diagnostic, and formal PR CI remains binding.
  #1217: `--precheck` classifies the same pinned diff as the full run: `native=1` runs Swift and coverage, `native=0` skips them; `node=1` runs a partial Node selection of affected tests with per-file reasons and selected/total counts, `node=0` skips it. Its script-identity and orphan-lock checks still refuse early, while missing node_modules or Playwright does not block it. The summary has `mode=precheck` and ends `PRECHECK_DONE`; this is never a PR Gates row. The full run and formal CI remain binding.
  #1206 D01: local full gates and Hosted `app-facing` make one shared decision, `appFacingAtCommits` (`mado-verify/scripts/app-facing-rules.mjs`) on that pinned `mergeBase` and `head` with the range's NUL-separated `git diff --name-only -z --no-renames` list: owner-gates' selector prints it as `app-facing=<0|1>` (with `app-facing-reason=` in the summary) and Hosted as `app-facing=yes|no`. Neither reads a pattern from `owner-gates.sh`. A newline inside a file name is never a new path; an empty range, a rules file it cannot read or another uncertain policy runs the App tests and prints `yes`; a range or path list it cannot read is a refusal with no `app-facing=` line.

  #1207 D02: `evidence.mjs` uses that same App-facing decision for render, post, record and check. On a range requiring App tests it rejects a skip claim in `scopeSkip`, lane status, command or key line; a passing run needs a positive `Tests run:` count with zero failures and errors. `apptests=0` proves only the process exit. A missing or empty range never justifies a skip, and a shallow history without the rules file remains uncertain. Retained permission skips and exit 70 NOT VERIFIED still have their existing meanings.
  exit 1 means at least one lane failed. Inspect the failed lane logs, fix the failure and rerun before pushing;
  `DONE` alone does not mean PASS. Its `design:check` needs `npm ci --ignore-scripts` and Playwright Chromium in the
  gated worktree; without them it fails closed (`design≠0`).

#### Catch combinations early, not at PR time

The 2026-10-26 combination bugs (#134 × #108, P3-10 × #134, #136 × #134) came from branches that changed the same core
files in parallel for one or two days, with the clash found only at the PR rebase. The fix is the trunk-based rule:
keep branches short, integrate often, and never let two branches own one core module at once.

- **Before dispatch:** `scripts/overlap-check.py claim --record <issue> -- <paths from the brief's "You own" line>` (a trailing `/`
  matches a directory). It lists in-flight branches that already change those files since they left main.
  `SHARED` code file → sequence the items, or branch the new one from the other branch when that one is close to merge
  or is groundwork for it. Ledger rows are not core files; `resolve_rows.py` merges them.
  `HOTSPOT` (a file in `scripts/hotspots.txt`: the string catalog `App/Resources/Localizable.xcstrings`, the Table
  Recognition adapter and flow, the canvas controller) → **same-feature tickets on one hotspot are sequenced**: the
  second starts after the first merges, or stacks on it; never two parallel branches (#930, from #927). A clear claim
  writes `~/.mado/herdr/claims/<issue>.json` (`--record`; a refused or failed one removes an older record), and
  `new-task-worktree.sh` refuses an issue without it. A claim also meets the other issues' records (`claim #<n>`), so
  two items claimed in one wave on one hotspot are sequenced before either has a worktree; a record counts until its
  task branch (bound at dispatch) is gone or has landed on main (rebase, squash or merge commit, judged by content even
  when the branch is kept; a branch main has since changed again on the same lines still counts: delete it), and an
  unbound record of an item you dropped is removed by hand. Claims are checked and written without a lock, so claim
  and dispatch one item at a time. `new-task-worktree.sh` runs the claim again right before it creates the worktree,
  against the base it branches from, not the record's upstream (a stale record: main moved, or a later branch or claim
  took a path) and refuses on any overlap. Key-level reuse of catalog strings (#929) is separate.
- **After every merge to main:** `git fetch`, then `scripts/overlap-check.py trial` (information, not an order to rebase
  everything; see **One landing slot** below). For every branch in a worktree it
  runs an in-memory `git merge-tree` (no worktree is touched) and intersects the files each side changed:

  | Status | Meaning | Do |
  |---|---|---|
  | `CLEAN` | nothing shared | nothing |
  | `LEDGER` | only `docs/feature-ledger.*` conflicts | leave it to `rebase-ledger.sh` at PR time |
  | `OVERLAP` | no textual conflict, but both sides changed the same code file | rebase when it is the next merger (one landing slot), `rebase-verify.sh`, quick combination check by both auditors |
  | `CODE` | textual conflict in code | tell its implementer now what changed on main; rebase when it is the next merger; send the conflict to the implementer if it is not mechanical |
  | `EMPTY` | no commits of its own yet; `UNCOMMITTED` means edits the check cannot see | tell the implementer what changed on main |
  | `MERGED` | all its patches are on main | remove the worktree now (standing approval, step 8), unless it is a pane home |

  Exit 0 = clean or ledger only, 1 = overlap, 2 = code conflict.
- **Merge as soon as ready.** A green, audited, smoked branch merges now; holding it for another item only lengthens
  the window in which combinations form. No merge queue: the delegator already merges one PR at a time.
- **Rebased PR push:** direct `git push` is blocked. On your own unmerged PR branch, obtain the full current remote
  tip OID and run `python3 scripts/codex-rules/push-guard.py --expected-remote-oid <oid>`. The script uses an exact
  lease and refuses `main`. Ordinary topic pushes use the same script without a lease.
- **One landing slot (user 2026-11-28: 「按这个新规则写进 skill」).** At any time one PR owns the landing slot: the next one to
  merge. Only that PR is rebased, once, when it enters its final verification (gates, evidence, PR lint rows), then it
  merges. Other ready or in-flight PRs are not rebased after each merge, because under the strict up-to-date rule an
  early rebase is thrown away by the next merge and its evidence is re-recorded each time (this week: #877 and #876
  each paid a full re-record). Pre-audit gates and audits may run on any head; only the final landing run is bound to the
  slot. The slot goes to the PR that is ready first; if two are ready, the smaller one (next bullet). Count PRs that still
  needed more than one rebase in the handoff log. This replaces the earlier "rebase every OVERLAP/CODE branch now" rule.
- **Conflict-aware ordering (#916).** When two ready PRs conflict or overlap (`trial` shows `CODE` or `OVERLAP`
  between them), land the smaller one first and rebase the bigger one once. A big branch rebased behind a stream of
  small ones pays gates, PR-lint rows and evidence each time (PR #909: two rebases before it landed).
- **Post-rebase refresh: not scripted (decision, #916 item 4, 2026-11-27).** The issue proposed scripting the
  Gates-row and evidence refresh after a `CODE same` rebase. It stays a manual step, for these reasons:
  1. The mechanical part already exists. `gates-rows.mjs <summary> --ci run.json --head <sha>` writes the rows from
     the owner-gates summary and the new head's CI run. Neither exists until the rebased head is pushed and gated.
  2. What remains is a judgement: which measured PASS rows stay bound to the audited head with `CODE same
     <audited-sha>` in Source, and which must be rerun. A script that rewrites the Gates table from a
     `rebase-verify` verdict is the "stamp an unrun head as PASS" failure that step 8 and the PR-body lint forbid,
     moved into a tool that cannot see which head each run measured.
  3. The evidence part needs no new record on `CODE same`. `rebase-verify.sh` covers the new head,
     `evidence.mjs check --head <audited-sha>` prints `case=head-moved` for the audited record, and #772's
     `reuse-check.mjs` already decides when local Swift/lcov results carry over. A `CODE differ` rebase needs a new
     `/mado-verify` run by design.
  Revisit if a PR still needs more than one rebase after the ordering rule. Count those in the delegator handoff log.

### 5.7 Doc gardener

**Once a day on main, not per PR** (user 2026-11-04: 「之后mado-doc-gardener 每天跑一次，当前跑得太频繁了」,
choosing a daily sweep on main). Rules: `docs/agents/doc-gardening.md` §When it runs. PR bodies carry
`Ledger-Gardener: DAILY <base7>..<head7> (covered by the daily sweep)`.

Daily: in `picsee-wt/owner-gates`, `git switch --detach origin/main`, then
`node scripts/ledger/garden-gate.mjs <last-swept-main> origin/main` (`~/.mado/gardening/last-daily-sweep`). On `RUN`:
- **Claude:** the `mado-doc-gardener` subagent. It runs on Haiku (`model: haiku` in its agent file; user decision
  2026-10-25: 「mado-doc-gardener will be powered by Haiku model, from now on」); do not override the model when
  dispatching it.
- **Codex:** the custom agent of the same name.

Pass it the mode `pr`, the worktree, `<last-swept-main>..origin/main` and a context paragraph. It edits only Part 3
area-review rows and cautious fixes, and never commits. **Never give it a worktree an implementer is using**
(2026-10-26: it left uncommitted ledger edits in two active implementer worktrees). After the run, write the swept
main head to `~/.mado/gardening/last-daily-sweep`.

| Verdict | Action |
|---|---|
| SKIP / CLEAN | Record the swept head; nothing to commit. |
| UPDATED | Save `git diff` as a patch, `git restore`, apply it on a `docs/garden-<date>` branch, commit as `docs(ledger): garden <base7>..<head7>`, open a small PR with its line. |
| NEEDS-OWNER | Fix the named rows (only 限制/在哪) in that PR, or ask the user. Then run the gate with `--since <swept head> --verdict NEEDS-OWNER`. |
| BLOCK | A merged commit weakened acceptance or upgraded a row without evidence. Tell the user, open an issue, fix it in the garden PR (acceptance changes only in their own commit quoting the user). |

Typical NEEDS-OWNER causes:
- a 怎么确认 cell over ~150 visible chars or 3 sentences;
- an over-claim, such as "@1x passed" for something only `open -a` drove, or "move" when it was a rename;
- a dropped caution that is still true;
- a missing `在哪` path;
- an unlinked smoke claim, since implementer smoke has no record;
- a declared name (entitlement, command) that disappeared from every row.

**Acceptance changes** (the text before 「限制：」) need the user's decision, quoted verbatim, in a separate
`docs(ledger)` commit. Do the same for plan text the decision invalidates (§10 metrics, WP lines).

### 5.8 PR and merge

Rerun a failed CI job only when it did not fail on main's latest run. A CI flake or test-fix ticket
closes only after `.agents/skills/mado-delegator/scripts/main-ci-status.sh --two-green` passes.

PR body sections:
- **Summary**, what and why;
- **Review**, both auditors' rounds plus a Still open list;
  for an App-facing diff, also the `Hosted-Preaudit:` line each audited head had (SKILL step 4, #912). That line is
  diagnostic: it never becomes the `app-tests` Gates row or its PASS, which come only from the PR's own CI run;
- **Gates**, with numbers;
  source the local retained count from `apptests-retained`, and mark hosted CI as binding for `app-tests`.
  An opted-in hosted failure makes the local App row FAIL. The node-tooling Source names skipped
  suites; both optional suites skip only when every changed path is in the reviewed native-only set.
  A `swift` or `lcov` skip becomes N/A with the reason in Source on a documentation-only diff.
- the `无用户可见变化` lines;
- the `Ledger-Gardener: DAILY …` line (§5.7);
- the `Device-Smoke:` line (below);
- the attribution line.

For a UI PR, include the contract's per-state table: pinned design tree OID and HTML/manifest hashes, the
design-derived automated assertions for each changed reachable state, and its status (`AUTO-PASS` / `FAIL` /
`PENDING(<WP>)` / `NOT VERIFIED`). `AUTO-PASS` is not a visual pass; signed App versus pinned Prototype parity runs in
batches on `main` (user 2026-10-25: 「分层：PR 自动测 + 批次真机」; see `docs/agents/ui-parity-contract.md`). Do not
apply `PENDING` to a reachable state. Other prototype states remain separately tracked, including #92.

**Device smoke before merge** (user 2026-10-27: 「do a one-flow device smoke test of the changed path before
merging, and keep the full parity run in batches」, #175). CI and audits never drive the App as a user does. For
every PR that changes user-visible behaviour, you (never the implementer) build the candidate head signed, take the
GUI lock, launch, pass doctor, drive one flow through the changed path from its `features/` recipe, clean up and
release. `FAIL` blocks; `NOT VERIFIED` needs a named blocker and the user's OK. Docs/test/model-only PRs write
`Device-Smoke: n/a — <reason>`.

The verdict follows the App build inputs, not the head SHA (#734, owner 2026-11-16: 「4 smoke 跟 App 输入走」):

- **Order.** Final stage: landing window → rebase (`rebase-ledger.sh`) → `rebase-verify.sh` → combination check if
  it says `CODE differ` → gates → smoke last, on the candidate head you will merge. Smoking earlier only costs a redo.
- **Record.** In the clean worktree you smoked, at that head, run `node scripts/ci/app-inputs-hash.mjs --verify-host`.
  It hashes the committed tree's App inputs plus the pinned toolchain: device.py's own build inventory (App/,
  Packages/, project.yml, UITests/, TestAssets/, root Info.plist, Resources/, resources/; one list, a test keeps them
  equal), the device build driver (`scripts/device/build.sh`, `scripts/device/device.py`: Xcode selection, scheme,
  configuration, re-signing), the Xcode/XcodeGen pin in `.github/actions/xcode-setup/action.yml`, and any xcconfig,
  entitlements, xcstrings, xcprivacy, Info.plist or `.lproj` file. It refuses uncommitted App inputs, and with
  `--verify-host` refuses a host `xcodebuild -version` or `xcodegen --version` other than the pin (device.py itself
  builds only with its `LOCKED_XCODE_BUILD`, which a test keeps equal to the pinned build). device.py runs the first
  `xcodegen` on PATH; since #1119 C its build runs `--verify-host` first and refuses before any compile on a mismatch,
  recording the checked xcodegen version, path and App-inputs hash under `toolchain` in `build.json`. This Mac's Homebrew one (2.46.0) is not the pinned 2.44.1 that CI downloads; the refusal
  prints the exact install command. Install the pinned release into `.build/ci-tools` as the pin does, then put
  `.build/ci-tools/xcodegen/bin` first on PATH for both `scripts/device/build.sh` and `--verify-host`. Write `Device-Smoke: PASS <head7> run=<id> inputs=<hash> — <flow>`; the `device-smoke`
  Gates row keeps the smoked SHA and needs no `CODE same`.
- **Carry-over.** The PR-body lint hashes the smoked SHA from the Device-Smoke line and the PR head (Git trees
  only). The claimed `inputs=` must equal both: then the verdict stays, whatever else moved (docs, AppTests, CI
  tooling). Either different → refused with one reason; redo a smoke covering the changed paths. Not computable
  (missing or partial pin, git failure, or a smoked SHA this clone does not have, such as a pre-rebase commit) →
  refused with a reason that says to fetch the commit or deepen the clone. Smoking last on the candidate avoids that.
- **Transition.** On a PR that changes any App input, a PASS without `inputs=` is refused. The head-SHA-only form
  `Device-Smoke: PASS <head7> run=<id> — <flow>` stays accepted only for tooling-only PRs. `n/a` and `NOT VERIFIED`
  lines are unchanged; `inputs=` belongs on PASS lines only.
- **Not covered.** Local machine state outside the pin (keychain, signing certificates, SwiftPM caches), AppTests/
  (not in device.py's inventory), the other device helpers (launch, input, screenshots) and CI/release tooling.
  MadoKit's own tests, UITests/ and TestAssets/ are inputs, so a change there costs a new smoke (conservative).
  **`run=` is not checked against the run record**: nothing ties the run ID to the smoked SHA or to `inputs=`, so a
  line with a fresh SHA and hash but an old run still passes the lint (owner 2026-11-21: recorded Medium; a follow-up
  ticket has device.py write the hash into `build.json`). Until that lands, before merging an App PR the delegator
  opens the run's `build.json` and checks by hand that its `fullSHA` (or `sha`) is the Device-Smoke SHA; if not, the
  smoke is redone.

The smoke writes no validation record and promotes no ledger row.

Then wait for CI and merge:

```sh
for i in $(seq 1 20); do [ "$(gh pr checks $P | wc -l)" -gt 0 ] && break; sleep 15; done   # checks may not register at once
gh pr checks $P --watch --interval 30
AUDITED_HEAD='<paste the full SHA from the mado-verify evidence comment for this PR>'
.agents/skills/mado-delegator/scripts/merge-gate.sh $P --audited "$AUDITED_HEAD"
# Shadow verdict only: compare it with reality, then merge manually under the existing rules.
gh pr merge $P --rebase; git pull --ff-only origin main
```

---

## 6. Device validation (macos-device-test)

The validation role belongs to someone other than the implementer; the delegator has been doing it. Read
`.agents/skills/macos-device-test/SKILL.md` and `features/*.md`. Device runs happen only on the mini.

### Desktop GUI lock (shared with mdpro — agreed 2026-10-24)

The mini has one desktop, and mdpro's device tester drives it too. Two drivers at once steal focus, send keys to the
wrong app and corrupt each other's screenshots. A Mado run once overlapped mdpro's batch B6b because Mado didn't
know about the lock. Both projects use the shared lock (mdpro ADR-0134 decision 6, protocol from ADR-0141 WI-2):

- **The lock** (mdpro ADR-0141 WI-2; both sides run the same protocol): the directory `~/.cache/desktop-gui.lock/`
  holds an `owner` file of exactly eight key=value lines, and that file is the one that counts. Mado writes
  `project=picsee`, `session`, `batch=<run-id>`, `start`, `pid`, `expected_minutes`, `purpose` and
  `acquisition_id=<uuid4>`. Every acquire and release runs under the permanent flock mutex
  `~/.cache/desktop-gui.mutex`; never delete, rename or hand-edit either path.
- **When to take it:** before the **first GUI-driving action** of a run: launching the app, panels, keystrokes,
  mouse, drags, `screencapture`, app activation. Keep it across relaunch sub-runs.
- **When to release it:** only after the app has quit (after `cleanup.sh`), including aborted runs. Builds, log
  reads and shell work don't need it; builds use the heavy lock.
- **Helper:** `.agents/skills/mado-delegator/scripts/gui-lock.sh acquire|wait|release|status`. `acquire` and `wait`
  print `ACQUIRED <run-id> acquisition_id=<uuid>`; keep the id for `release <run-id> --acquisition-id <uuid>`. It
  exits 75 when the lock is busy (and when `wait` times out); `release` exits 1 (`REFUSED`) unless the owner is
  well formed, `project=picsee`, and carries the same batch and acquisition id.
- **If it's held:** no GUI at all. Poll every 60 s (`wait`). After the holder's `expected_minutes` + 15, stop and
  tell the user. Never remove another project's lock; report a stale-looking lock to the user instead.
- **Courtesy:** message mdpro-delegator (`SendMessage` / cross-session) when a run starts and ends, and check with
  them before each mini GUI run. mdpro does the same.

```sh
RUN_DIR="$HOME/.mado/device-runs/$(date +%Y%m%d-%H%M%S)-<ledger-ids>"
scripts/device/build.sh "$RUN_DIR"          # signed Debug of HEAD; refuses dirty or untracked inputs
scripts/device/launch.sh "$RUN_DIR"         # records PID, executable, birth time
scripts/device/doctor.sh "$RUN_DIR" --expected-sha <sha7>   # 12 lines must PASS before driving
…drive…
/usr/bin/log show --start "$(cat $RUN_DIR/start.txt)" --style compact --predicate 'subsystem == "io.github.anzchy.mado"' > $RUN_DIR/app.log
scripts/device/cleanup.sh "$RUN_DIR"        # kills only the recorded PID
```

Driving tools (all synthetic input, which must be disclosed in the record):
- `scripts/device/kc.sh RUN KEYCODE [command shift …]` for named keys: Return 36, Esc 53, Tab 48, ←→ 123/124,
  ⌘O = `31 command`, ⌘W = `13 command`, ⌘Q = `12 command`, ⌘⇧G = `5 command shift`. `key.sh` types exactly one
  printable character and nothing else.
- `.agents/skills/mado-delegator/scripts/panel-choose.sh RUN FOLDER`: for folder grants in an open NSOpenPanel or powerbox of the run's
  Mado (needs `RUN/picsee.pid`; the ⌘O AXDialog window, or the reconnect sheet of window 1, not yet driven live), press ⌘⇧G, write the folder path into the Go-to field **through accessibility**, read it back,
  confirm field focus before Return, check the sheet closed while the panel remains open, then press Return for Open. It reports `chose:` only after the panel closes and the app writes a fresh recent-folder receipt matching the canonical requested path. File choices and panels that write no recents fail with `no confirmed choice`. It prints
  `input-source: <id>` (read-only) for the record and doesn't touch the pasteboard. The old ⌘A ⌘V paste never reached
  the field (run probe-228, 2026-10-28): every pick silently took the panel's remembered folder.
- `.agents/skills/mado-delegator/scripts/drag2.sh X0 Y0 X1 Y1`: a CGEvent drag from a Finder list-view row with a press-hold. Finder starts a real
  drag session. computer-use drags never arrived.
- `.agents/skills/mado-delegator/scripts/menus.sh PID` (menu item enabled states), `scripts/axlist.sh PID`, `scripts/click.sh`/`move.sh X Y`, AX clicks via
  `osascript -e 'tell application "System Events" to tell (first process whose unix id is PID) to click …'`.
- Window title via `get name of every window`. Screenshots: `screencapture -x -R480,110,960,640` (window region)
  into `$RUN_DIR/shots/`. Never put screenshots in the repo.

Rules and gotchas:

- **The user's `~/Applications/Mado.app`** has the same bundle ID and shares the sandbox container, preferences and
  bookmarks with every test build. If it is running, stop and tell the user; never kill it. Finder "Open With" picks
  the registered copy, so Open With can't be validated while it is installed.
- **A relaunch needs a new run directory** (cleanup retires the old one). Create `<RUN>-b-…`, copy `bundle.path` and
  `build.json` into it, then `launch.sh`.
- **Fixtures** are copied from `TestAssets/` with manifest hash checks and written to `fixtures.sha256.json`
  (relative path → sha). Files you will move, delete or drag from Finder go **outside** `fixtures/` (for example
  `folders/`, `drag-src/`), because Finder writes `.DS_Store` and doctor's fixture check fails.
- **Finder `.DS_Store` in the source tree** makes `build.sh` refuse. Move them out of the repo intact to
  `~/.mado/handoff/ds_store-backup-<ts>/`; never delete them.
- **For drag tests,** use files the app has **never opened**. An earlier `open -a` of the same path gives the process
  access and hides access defects (this masked #73 once). Close stray Finder windows first, or the drop lands in them
  and Finder *moves* the file.
- **Granting folders through the powerbox** writes roots into the shared container. List the root IDs you leave
  behind in the record. Don't edit the store. Moving the store files aside for a cold start needs the user's approval
  each time.
- **Timing-dependent states** (page-24 reading, Cancel Reading, loading/cancel) can't be caught on a local SSD. Record
  them as NOT VERIFIED (timing), never FAIL.
- **NOT VERIFIED (user steps / other machine):**
  - @2x (needs the MacBook);
  - trackpad pinch;
  - a real-mouse drag;
  - VoiceOver;
  - Chinese system UI;
  - System appearance and Reduce Motion;
  - Finder default handler and double-click;
  - memory pressure.

**Record:** add a run section to `docs/validation/P<n>.md`. It contains:
- machine facts, SHA and fixtures;
- deviations: synthetic input, keystroke into the panel, anything unexpected;
- a numbered check table with ledger ID, check and result;
- the "没有检查的" list.

Update only the 限制 of the affected rows. Commit with the trailer `Validated-by: mado-delegator
run=<run-id>`, garden it, open a `docs/validation` PR and merge.

**When validation finds a defect** (as with #73):
1. File an issue with the evidence and the likely cause from reading the code.
2. Write the ledger limit as FAIL.
3. Brief a fix (often High).
4. Re-validate on device after the merge.

---

## 7. Talking to the user

- Write in Chinese, plainly. Lead with the outcome, then what's next. Say clearly what is waiting on them.
- **Ask only for genuine decisions:** product behaviour, acceptance changes, budget, anything destructive or
  outward-facing. Give 2–4 options and a recommendation. A Codex delegator has no AskUserQuestion tool, so put the
  question in its final reply.
- Record decisions verbatim:
  - in the commit body for acceptance and plan changes;
  - in the roster plan for roster and model rules;
  - in `~/.mado/handoff/20261031-delegator.md` for the session log (rotated 2026-10-31 from `20261022-migrate-to-mini.md`).
- Report budget. Codex weekly usage shows in Codex panes ("weekly limit: N% left"). Codex quota recovery does not
  reactivate gpt-auditor; only an explicit user restoration does.

---

## 8. Hard rules (never break)

- Sandbox stays on. No Full Disk Access, no entitlement bypass, no pre-granted folders, no copying files into the
  container. No container or store edits without the user's approval.
- Never change system or privacy settings. Never empty the Trash. Never click web links during device runs.
- Never kill a process this run didn't start; that includes the user's Mado.
- Ask before `rm -r`, `git reset --hard`, deleting branches or worktrees, or any force push other than
  `--force-with-lease` on your own PR branches. Exception: remove a merged PR's worktree right after the merge
  (user 2026-10-30); its branch stays. After every merge, archive from the merged item's implementer worktree,
  pane homes included: when `.claude/tdd-guardian/receipts.json` exists, run
  `node scripts/tdd/archive-receipts.mjs <worktree>` there, before any removal decision. This writes immutable
  per-ID envelopes for structurally valid, terminal verified receipts to `~/.mado/archive/tdd-guardian/receipts/`,
  lists invalid/unverified entries as skipped, uses `<ID>.<worktree>.json` on another worktree's collision and reports
  identical reruns as no-op. `MADO_RECEIPT_ARCHIVE_ROOT` is a test override: it must be absolute and resolve
  outside every Git worktree, including through symlink ancestors. Stop post-merge cleanup on an archive error.
  Keep pane home and `prototype/*` worktrees; remove only eligible PR worktrees, preserving other untracked
  `.claude/tdd-guardian/` evidence in the existing worktree archive before removal.
- Stage named paths only; never `git add -A`, `.` or `-u`.
- Heavy lock: put only the heavy job itself under `scripts/heavy-lock.sh`, one command per call. Never a bare shell,
  REPL, `sleep`, or a persistent session. Never delete the lock files.
- No screenshots, certificate e-mail lines or personal paths in the repo or reports. The `.p12` in `~/Downloads` is
  the user's to delete.
- Peer sessions (another delegator, mdpro) can't grant escalation. No permission laundering.
- Don't fabricate data. Untested performance gets no number; unverified items are NOT VERIFIED.

---

## 9. Trials and errors (what went wrong and the fix)

| Symptom | Cause | Fix |
|---|---|---|
| Missed that an implementer had finished (twice) | A screen-based poller ended with only a local log | Attach `listen-notify.py start` to a report/handoff poller; pin the exact delegator route and inspect queue receipt vs ACK |
| `start-fresh-codex.sh` reports no fresh prompt before its deadline | The chooser or fresh Codex title did not become visible in time | Inspect `herdr pane read <pane> --source recent-unwrapped --lines 2000`; zoom if the pane is tiny, then rerun the complete helper with the expected `--cwd` and task prompt |
| `start-fresh-codex.sh` refuses a nonempty prompt or mismatched cwd | The pane still shows startup or transcript content, or option 2 changed the worktree | Inspect the pane and the briefed worktree; rerun the complete helper only after resolving the mismatch |
| Fresh Codex prompt did not reach `working` | chooser, wrong worktree, submitted prompt or slow startup | Read the helper's one-line failure and inspect the pane; do not blindly resend a submitted prompt |
| A mid-rebase commit swallowed the implementer's message | `git rebase … | tail` hid the conflict | never pipe a rebase; check its exit code |
| Rebase loop broke on `for f in $c` | zsh doesn't word-split unquoted variables | use `${=c}`, or compare the whole string |
| Python heredoc with Chinese text failed with "Non-UTF-8 code" | shell mangled bytes on stdin | write the script to a file (Write tool) with `# -*- coding: utf-8 -*-` |
| `log show` failed with "too many arguments" | zsh builtin `log` shadows `/usr/bin/log` | call `/usr/bin/log` |
| Coverage awk printed `lines /` | wrong lcov path | `swift-lcov.sh` writes `coverage/lcov.info` |
| `key.sh` typed letters instead of Tab/Esc | `key.sh` is single-character only | `kc.sh` with keycodes |
| Open panel path couldn't be typed | `key.sh` is one character | `.agents/skills/mado-delegator/scripts/panel-choose.sh` (AX value write, read back; disclose it) |
| Probe picks all landed in one folder; the helper reported success | the synthetic ⌘V never reached the Go-to field, so Return confirmed the remembered folder | `panel-choose.sh` now writes the path via AX and reads it back; check the probe's own output before trusting a matrix |
| Open panel showed `…095720-跑01-grid-explore、fixtures、grid` and never navigated (2026-10-25) | `panel-choose.sh` typed the path with `keystroke` under a Chinese IME (Doubao Pinyin) | Fixed in #119 by a pasteboard paste, which itself never reached the field (probe-228); since 2026-10-28 the helper writes the AX value. Never switch the user's input source |
| `launch.sh` failed in a relaunch dir | missing `bundle.path`/`build.json` | copy both from the first run dir |
| Doctor `window` FAIL at end of run | title is a non-fixture file name | disclose; doctor only knows fixture names |
| Doctor `fixtures` FAIL | files added after hashing, or `.DS_Store` from Finder | hash after copying; keep Finder-touched files outside `fixtures/` |
| `build.sh` refused: untracked `.DS_Store` | Finder browsing in the repo | move them out intact (don't delete) |
| A drag "passed" because of cache | the same path had been opened with `open -a` | drag files the app has never opened |
| A drop landed in another Finder window and *moved* the file | stray Finder window over Mado | move it back, close stray windows, redo, disclose |
| computer-use drag never arrived | tool limit | `scripts/drag2.sh` CGEvent drag |
| Finder Open With launched the wrong copy | `~/Applications/Mado.app` registered with the same bundle ID | NOT VERIFIED while the user's copy is installed |
| Gardener died on ECONNRESET | network | check `git status` for partial edits, rerun |
| Gardener NEEDS-OWNER again and again | over-long cells, over-claims, dropped cautions | write limits that state only what the record shows; keep cautions; one fact per clause |
| A brief's target was already fixed (Kimi trial) | brief written from an older audit head | a good implementer reports it and makes no empty commit; check `git log -S` before briefing |
| Implementer stopped at a fence (P1-02 ×2) | fences didn't allow a needed hook | read the code before writing fences; approve minimal amendments in a file |
| A Codex turn hung on "Reconnecting…" for 28 min | network drop | verify network, `Escape`, then "resume, commits so far: …" |
| gpt-auditor reported "no runs" | its sandbox can't take the heavy lock | tell gpt not to run Swift tests; delegator reruns owner gates and supplies evidence |
| Kimi poller false "question" | word match on screen | poll herdr status + handoff file |
| Implementer committed workflow reports into `.claude/tdd-guardian/` | the workflow writes prose there | fix-round item: remove them, keep copies beside the handoff |
| `matchingRoot`-style dead-code briefs | stale finding | check the current main first |
| Rebased commits lost their `#123 P2-05 …` body lines (2026-10-26) | `rebase --continue` message cleanup strips `#` lines | `rebase-ledger.sh` now passes `core.commentChar=';'`; check with `rebase-verify.sh` |
| A rebase looked clean but the merged code was wrong (#134 × #108, P3-10 × #134) | the conflict resolution created a new combination nobody audited | `rebase-verify.sh` exit 1 → quick combination check by both auditors before gates |
| Gardener left uncommitted ledger edits in implementer worktrees | it edits whatever worktree it is given | run it in `picsee-wt/owner-gates`, carry the diff as a patch |
| A later step committed on a detached HEAD | a `git switch` in a chained command failed and the chain went on | end every step of a multi-step command with `\|\| exit 1` |
| Base looked old / wrong diff range | the main checkout's local `main` is stale | always use `origin/main` after `git fetch` |
| Listener fired but the agent had not finished | a Codex "model at capacity" / TLS drop, or a Claude ECONNRESET, made the pane idle | read the pane; prompt "resume …"; re-arm a fresh listener event |
| A prompt sent right after `/clear` vanished | the pane was still redrawing | confirm `Context 0%` first, then resend |
| Owner-gates script gone after a session ended | it lived in a session scratchpad | use `scripts/owner-gates.sh` |

---

## 10. Where state lives

| What | Where |
|---|---|
| Plan, architecture, ADRs, ledger, validation records | repo `docs/` |
| Roster rules (a `.claude/rules/70-herdr-roster.md` rules file was planned but has never been written) | `docs/plans/20261021-herdr-roster-migration-plan.md` |
| Session handoff log (append every milestone and decision) | `~/.mado/handoff/20261031-delegator.md` (rotated 2026-10-31 from `20261022-migrate-to-mini.md`) |
| Timeline (WP status) | `~/.mado/timeline.json` (back it up before editing) |
| Briefs, requests, PR bodies | `~/.mado/herdr/delegator/`, `~/.mado/herdr/<agent>/` |
| Audit reports | Active: `~/.mado/herdr/opus-auditor/opus-<item>-audit-r<n>.md`, `-confirm-r<n>.md`; historical gpt-auditor reports remain evidence but receive no new dispatches |
| Gardener reports | `~/.mado/gardening/` |
| Device runs (evidence, screenshots, logs) | `~/.mado/device-runs/<run-id>/` |
| Delegator scripts and templates | `.agents/skills/mado-delegator/scripts/`, `.agents/skills/mado-delegator/references/templates/` (`.claude/skills/mado-delegator` is a symlink to the same folder); the auditors' rules file is installed at `~/.mado/herdr/delegator/audit-brief.md` (copy of `references/templates/audit-brief.md`) |
| Heavy lock | `scripts/heavy-lock.sh`; flock `~/.mado/locks/heavy.lock` (never delete) |

A Claude delegator also keeps auto-memory under `~/.claude/projects/-Users-jack-Documents-mac-app-picsee/memory/`. A
Codex delegator doesn't see it, which is one reason this guide and the handoff log exist.

---

## 11. Standing user decisions worth knowing

- **Merge authority and policies:** the delegator merges when there is no blocking C/H and CI is green. The Medium policy and C/H confirm rounds are as in §5.5.
- **Implementers:** Codex implementers run with `-s danger-full-access` and use `$tdd-guardian-workflow` (from P1
  wave 3). Kimi is admitted; it always runs K3.1 Pro at effort high (2026-10-24).
- **Auditors:** every tier runs three stages (#1005): gpt-auditor and opus-auditor blind and in parallel, then
  agy-auditor's final report through `dispatch-agy-audit.sh`, which the delegator applies as written; at most 2 rounds per item;
  send every audit and C/H confirm through `dispatch-audit.sh` (it `/clear`s opus-auditor, starts gpt-auditor through
  `start-fresh-codex.sh` and is done only when both acknowledged the head, #930). History: the 2026-10-25 morning
  decision 「Opus单审，gpt暂停」 (replacing the 2026-10-24 GPT-only override) was lifted the same afternoon ("audit now
  has gpt-auditor + opus-auditor at the same time, audit cap is two").
- **Ledger:** feature-ledger md and html are committed together.
- **Git:** force-with-lease is allowed only on the delegator's own unmerged PR branches.
- **Product decisions of 2026-10-24:**
  - ACCESS-03: a move or rename browses at the new place; reconnect is prompted only when the folder can't be found.
  - A folder opens on its first image by name, after the scan.

When in doubt, read the handoff log's latest entries, `gh pr list`, `gh issue list`, `herdr pane list` and each
pane's screen before acting.

### Live herdr status schema (2026-10-24)

`herdr agent get <name>` returns `result.type = agent_info` and the named agent in
`result.agent`, with `name` and `agent_status`. Report polling validates this envelope
and exact agent name; malformed or mismatched responses become `poll-error`, never completion.
Use sanitized real envelopes in fake-process tests. Before switching a new adapter to live
monitoring, run its status reader against a read-only real `herdr agent get` response;
a flat fake `{agent_status: ...}` is not an integration check. A queue receipt for
`poll-error` means monitoring stopped and needs repair/rearming, not that the task finished.
