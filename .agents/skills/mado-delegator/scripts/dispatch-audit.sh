#!/bin/bash
# dispatch-audit.sh <task> --worktree <wt> --branch <b> --head <sha> --gpt-pane <p> --gpt-cwd <auditor-worktree>
#   [--gpt-screen-cwd <path>] --gpt-request <file> --gpt-report <file> --opus-pane <p> --opus-request <file>
#   --opus-report <file> [--only gpt|opus] [--record-dir <dir>]
# #930 item 3: the one way to send an audit or confirm round. Both auditors get the round (dual audit); each one's
# acknowledgment (its agent reached `working` on a prompt that names the head, the request and the report) is recorded,
# bound to the head, in <record-dir>/<task>-dispatch.json (default ~/.mado/herdr/delegator/dispatch, real path).
# gpt-auditor starts through start-fresh-codex.sh (/new, #804; #1046: when it refuses before sending a prompt and its
# read-only check-fresh verifies an idle, empty, fresh composer with no dialog, prompt-and-confirm runs and the record's
# gpt-auditor entry names it in `fallback`; otherwise today's NOT DONE reason); opus-auditor is cleared with /clear and
# must show it cleared before its prompt, which is retried once only while the screen still shows Context 0%.
# #1019: cleared = within min(MADO_DISPATCH_CLEAR_SECS (default 10), MADO_DISPATCH_START_SECS) the HUD shows Context 0%,
# or the HUD shows no Context text (the live HUD drops it after /clear) and the session is PROVEN cleared (fix1): two
# polls in a row read the same screen. A newly cleared screen differs from the pre-/clear read and starts with Claude's banner
# (its logo row naming Claude Code v<n>) and has only blank rows or right-aligned notices between the banner and the
# input box (a prompt, a reply or any of its lines is conversation); the box is
# empty (listen-notify.py's classifier on `pane read --format ansi`; Claude's dim suggestion is not input) and the agent
# idle or done. The supported logo and notice layouts are deliberately narrow; unknown variants fail closed. An already
# fresh pane can remain identical: only a full clean banner or the exact short-pane logo tail,
# no other content above the empty box, and two agreeing post-/clear polls qualify. The short-tail case requires the
# pre-/clear screen to be identical; an arbitrary changed or blank screen never qualifies. A HUD
# showing Context above 0% is never accepted. The bound is a hard deadline: every herdr call and sleep in the wait is
# clamped to the time left. Not cleared: no prompt, NOT DONE (the reason names the bound and both variables).
# Exit 0 prints `dispatched <task> @ <head>: gpt-auditor acknowledged, opus-auditor acknowledged` only when both
# acknowledged this head; exit 1 prints `NOT DONE <task>: <auditor> not acknowledged (<reason>)` for each missing one
# (redispatch it with --only); exit 2 refuses before any pane is touched (arguments, worktree-preconditions.sh, a
# request that does not name the head, an auditor already acknowledged for this head). A record for another head is
# replaced: acknowledgments never carry over to a new head.
# #930 item 4 (from #941): each report path is resolved to its real path (~/.mado is a symlink to ~/.picsee/; the
# Codex sandbox's writable roots list only the real path) and must lie in a writable root of the Codex config
# (MADO_CODEX_CONFIG, default ~/.codex/config.toml; a missing config or one without roots refuses; fix1: the override
# prints a warning line on stderr, for tests only). A report under /tmp,
# in a missing or unwritable directory (fix1: access check plus a probe file created and removed), or already present
# (for an auditor being dispatched) is refused: there is no /tmp fallback.
# The real path is what the prompt, the record and the printed `report: <auditor> <path>` lines (for the listener) name.
# dispatch-audit.sh adopt <task> --worktree <wt> --branch <b> --head <sha> --gpt-request <file> --gpt-report <file>
#   --opus-request <file> --opus-report <file> --reason <text> [--gpt-pane <p>] [--opus-pane <p>] [--only gpt|opus]
#   [--record-dir <dir>]
# #1020: run right after the delegator sent an audit prompt by hand (this script or a pane failed). It sends nothing:
# one read-only `herdr agent list`, then each targeted auditor (both, or --only) must be found (on --<x>-pane, else the
# one agent named gpt-auditor/opus-auditor), be the right kind (codex/claude) and be `working` at that moment. Its entry
# in the same stage-1 record gets the normal fields with dispatched_at = acked_at = that second (UTC), plus manual: true
# and manual_reason (--reason with every control character and line separator flattened to a space, as printed:
# i1020-fix1); the other auditor's entry for this head is kept, done = both acknowledged, as above. Printed:
# `adopted <task> @ <head>: <auditor> acknowledged by hand (manual: <reason>)` per auditor (for the PR audit row), then
# the same done or NOT DONE lines and exit 0/1. Refused (exit 2, nothing written): no or blank --reason, the checks
# above (preconditions, requests, report paths), an auditor already acknowledged for this head, herdr failing, no
# unique entry, an entry found by name without a valid pane id, another agent kind, any status but `working`, or a
# report that already exists and is older than the adopt second (stage 2 judges a newer one by its content). No option
# skips the pane read. `adopt` is
# therefore not usable as a task ID.
MADO_DISPATCH_DIR=$(cd "$(dirname "$0")" && pwd -P) exec python3 - "$@" <<'PY'
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
import unicodedata

HERE = os.environ["MADO_DISPATCH_DIR"]
USAGE = ("usage: dispatch-audit.sh <task> --worktree <wt> --branch <b> --head <sha> --gpt-pane <p> --gpt-cwd <dir> "
         "[--gpt-screen-cwd <path>] --gpt-request <file> --gpt-report <file> --opus-pane <p> --opus-request <file> "
         "--opus-report <file> [--only gpt|opus] [--record-dir <dir>]")
REQUIRED = ["--worktree", "--branch", "--head", "--gpt-pane", "--gpt-cwd", "--gpt-request", "--gpt-report",
            "--opus-pane", "--opus-request", "--opus-report"]
OPTIONAL = ["--gpt-screen-cwd", "--only", "--record-dir"]
SAFE_TASK = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
PANE = re.compile(r"w[0-9]+:p[A-Za-z0-9]+")


class Refused(Exception):
    pass


class NotAcked(Exception):
    pass


def usage(message=USAGE):
    print(message, file=sys.stderr)
    sys.exit(2)


def timer(name, default):
    raw = os.environ.get(name, default)
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", raw) or not 0 < float(raw) <= 300:
        usage(f"dispatch-audit: invalid {name}")
    return float(raw)


def parse(argv):
    if not argv or argv[0].startswith("-"):
        usage()
    task, rest, opts = argv[0], argv[1:], {}
    if not SAFE_TASK.fullmatch(task):
        usage(f"dispatch-audit: invalid task {task!r}; {USAGE}")
    while rest:
        key = rest[0]
        if key not in REQUIRED + OPTIONAL or key in opts or len(rest) < 2 or not rest[1]:
            usage()
        opts[key], rest = rest[1], rest[2:]
    if any(key not in opts for key in REQUIRED) or opts.get("--only", "gpt") not in ("gpt", "opus"):
        usage()
    if not PANE.fullmatch(opts["--gpt-pane"]) or not PANE.fullmatch(opts["--opus-pane"]):
        usage()
    return task, opts


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def herdr(*args, timeout=10):
    try:
        result = subprocess.run(["herdr", *args], text=True, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired, UnicodeDecodeError) as exc:
        raise NotAcked(f"herdr {' '.join(args[:2])} unavailable: {type(exc).__name__}") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:120]
        raise NotAcked(f"herdr {' '.join(args[:2])} failed: {detail or result.returncode}")
    return result.stdout


def claude_entry(pane, timeout=10):
    try:
        agents = json.loads(herdr("agent", "list", timeout=timeout))["result"]["agents"]
        matches = [a for a in agents if a.get("pane_id") == pane]
        if len(matches) != 1 or matches[0].get("agent") != "claude":
            raise ValueError
        return matches[0], agents
    except (KeyError, TypeError, ValueError) as exc:
        raise NotAcked(f"agent list has no unambiguous Claude entry for {pane}") from exc


ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def percent_in(screen):
    found = re.findall(r"Context\s+[^\d\n]*?(\d+)%", ANSI.sub("", screen))
    return int(found[-1]) if found else None


def context_percent(pane):
    return percent_in(herdr("pane", "read", pane, "--source", "recent-unwrapped", "--lines", "200"))


def wait_status(pane, name, deadline):
    while time.monotonic() < deadline:
        entry, _ = claude_entry(pane)
        if entry.get("name") != name:
            raise NotAcked(f"agent name was lost on {pane}")
        if entry.get("agent_status") == "working":
            return True
        time.sleep(POLL)
    return False


_LISTEN = []


def listen_notify():
    """listen-notify.py, imported (not copied): its tested Claude input-box classifier and screen parser (#1019)."""
    if not _LISTEN:
        try:
            spec = importlib.util.spec_from_file_location("mado_listen_notify", os.path.join(HERE, "listen-notify.py"))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            _LISTEN.append((module._claude_input_state, module._parse_screen))
        except Exception as exc:  # fail closed: without the classifier nothing counts as cleared
            raise NotAcked(f"cannot load the Claude input-box classifier ({type(exc).__name__}); no prompt sent") from exc
    return _LISTEN[0]


def claude_input_state(screen):
    """empty, typing, dialog or unknown."""
    return listen_notify()[0](screen)


# #1019 fix1: Claude's banner is its logo row naming `Claude Code v<n>` as the first row drawn, then the logo's other rows
# (live fixtures/claude-screens/idle-fresh.ansi). Under it a cleared session draws only blank rows and right-aligned
# notices such as `✘ Auto-update failed` until the input box; any other row (a user prompt, a reply, its indented
# lines, a table) is conversation. Prose that names Claude Code is not the banner.
LOGO = "\u2580\u2584\u2588\u2596-\u259f"  # ▀ ▄ █ and the quadrant blocks ▖..▟ (▐ ▛ ▜ ▝ ▘)
BANNER_ROW = re.compile(rf"\s*[{LOGO}\u2590][{LOGO}\u2590 ]*\s+Claude Code v\d+(?:\.\d+)*\s*")
LOGO_ROWS = (re.compile(rf"\s*[{LOGO}\u2590][{LOGO}\u2590 ]*\s+(?:Opus|Sonnet|Haiku) [\d.]+ · Claude Max\s*"),
             re.compile(r"\s*▝▝\s+▝▝\s+(?:~/|/…/)[^\s]+\s*"))
SHORT_LOGO = re.compile(r"\s*▝▝\s+▝▝\s*")
NOTICE_ROW = re.compile(r" {20,}✘ Auto-update failed · (?:Run|Try) claude doctor\s*")


def fresh_screen(screen, before):
    """(plain screen, None) only for a supported clean banner layout, or an identical, already-fresh short logo tail.
    Above the box, only the bounded logo and an explicitly recognized right-aligned notice may appear."""
    plain, _, rules = listen_notify()[1](screen)
    text = "\n".join(plain).strip("\n")
    same = text == before
    top = rules[-2] if len(rules) >= 2 else len(plain)
    drawn = [i for i in range(top) if plain[i].strip()]
    if same and len(drawn) == 1 and SHORT_LOGO.fullmatch(plain[drawn[0]]):
        return text, None
    if not drawn or not BANNER_ROW.fullmatch(plain[drawn[0]]):
        return text, "without Claude's banner at the top"
    end = drawn[0] + 1
    for pattern in LOGO_ROWS:
        if end < top and pattern.fullmatch(plain[end]):
            end += 1
        else:
            break
    if any(not NOTICE_ROW.fullmatch(plain[i]) for i in drawn if i >= end):
        return text, "with conversation rows above the box"
    return text, None


def plain_screen(screen):
    return "\n".join(listen_notify()[1](screen)[0]).strip("\n")


def wait_cleared(pane, deadline, before):
    """#1019: Context 0%; or no Context in the HUD and two consecutive polls reading the same proven-cleared screen
    (fresh_screen) with an empty box and the agent idle or done. Context above 0% is never accepted. `deadline` is
    hard: every herdr call and sleep is clamped to the time left, and nothing is accepted after it."""
    bound = min(CLEAR, START)
    seen = {"read": False, "percent": None, "box": "unknown", "status": None, "screen": "not read"}
    agreed = None

    def expired():
        within = (f" within {bound:g}s (min of MADO_DISPATCH_CLEAR_SECS, default 10, and MADO_DISPATCH_START_SECS); "
                  "no prompt sent")
        if not seen["read"]:
            return NotAcked(f"/clear was not confirmed on {pane} (no screen read finished){within}")
        if seen["percent"] is not None:
            return NotAcked(f"/clear did not reach Context 0% on {pane}{within}")
        return NotAcked(f"/clear was not confirmed on {pane} (no Context in the HUD; input box {seen['box']}, agent "
                        f"{seen['status'] or 'no status'}, screen {seen['screen']}){within}")

    def left():
        return deadline - time.monotonic()

    def call(read):
        if left() <= 0:
            raise expired()
        try:
            return read(min(10.0, left()))
        except NotAcked:
            if left() <= 0:
                raise expired() from None
            raise

    while True:
        screen = call(lambda limit: herdr("pane", "read", pane, "--source", "visible", "--format", "ansi", timeout=limit))
        seen["read"] = True
        seen["percent"] = percent_in(screen)
        if seen["percent"] == 0:
            if left() <= 0:
                raise expired()
            return
        qualifying = None
        if seen["percent"] is None:
            seen["box"] = claude_input_state(screen)
            text, why = fresh_screen(screen, before)
            seen["screen"] = why or "cleared"
            seen["status"] = call(lambda limit: claude_entry(pane, limit))[0].get("agent_status")
            if seen["box"] == "empty" and why is None and seen["status"] in ("idle", "done"):
                qualifying = text
            if why is None and qualifying is not None and agreed == qualifying:
                if left() <= 0:
                    raise expired()
                return
            if why is None and qualifying is not None:
                seen["screen"] = "not yet confirmed by a second read"
        agreed = qualifying
        if left() <= 0:
            raise expired()
        if qualifying is None:  # a first qualifying read is confirmed by the next one at once
            time.sleep(max(0.0, min(POLL, left())))


def dispatch_opus(pane, prompt):
    name = "opus-auditor"
    entry, _ = claude_entry(pane)
    if entry.get("agent_status") not in ("idle", "done"):
        raise NotAcked(f"{pane} is {entry.get('agent_status')}, not idle; not cleared")
    before = plain_screen(herdr("pane", "read", pane, "--source", "visible", "--format", "ansi"))  # #1019 fix1
    herdr("pane", "send-keys", pane, "Escape")
    herdr("pane", "send-text", pane, "/clear")
    herdr("pane", "send-keys", pane, "Enter")
    wait_cleared(pane, time.monotonic() + min(CLEAR, START), before)
    herdr("agent", "rename", pane, name)
    herdr("pane", "rename", pane, name)
    entry, agents = claude_entry(pane)
    if entry.get("name") != name or sum(a.get("name") == name for a in agents) != 1:
        raise NotAcked(f"agent name {name} was not restored uniquely for {pane}")
    for attempt in (1, 2):
        herdr("agent", "prompt", name, prompt)
        if wait_status(pane, name, time.monotonic() + CONFIRM):
            return
        if attempt == 2 or context_percent(pane) != 0:
            break
    raise NotAcked("prompt sent but the agent never reached working")


def fresh_codex(*args, what="start-fresh-codex.sh"):
    try:
        result = subprocess.run(["bash", os.path.join(HERE, "start-fresh-codex.sh"), *args], text=True,
                                capture_output=True, timeout=START + 2 * CONFIRM + FRESH_STARTUP_WAIT + 120,
                                env={**os.environ, "MADO_FRESH_PROMPTS_MARKER": "1"})
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise NotAcked(f"{what} did not finish: {type(exc).__name__}") from exc
    return result.returncode, (result.stderr.strip().splitlines() or [f"exit {result.returncode}"])[-1], result.stdout


def dispatch_gpt(opts, prompt):
    """start-fresh-codex.sh (/new). #1046: when it refuses before any prompt was sent, `check-fresh` (read-only, the same
    screen parser) must verify an idle agent with an empty composer in a fresh session, no dialog; only then
    prompt-and-confirm runs. Returns the fallback note for the record, or None."""
    pane = [opts["--gpt-pane"], "gpt-auditor", "--cwd", opts["--gpt-cwd"]]
    if "--gpt-screen-cwd" in opts:
        pane += ["--screen-cwd", opts["--gpt-screen-cwd"]]
    code, detail, out = fresh_codex(*pane, "--prompt", prompt)
    if code == 0:
        if "start-fresh-codex: reused-fresh=1" in out.splitlines():
            return "reused already fresh idle Codex session; no /new sent"
        return None
    # i1046-fix1 (audit M1): fall back only on affirmative evidence that no prompt was attempted: a handled refusal
    # (exit 1) whose last stdout line is prompts-sent=0. A signal, a traceback or any other exit stays NOT DONE.
    if code != 1 or out.strip().splitlines()[-1:] != ["start-fresh-codex: prompts-sent=0"]:
        raise NotAcked(f"start-fresh-codex.sh: {detail}")
    try:
        checked, _, _ = fresh_codex("check-fresh", *pane, what="start-fresh-codex.sh check-fresh")
    except NotAcked:
        checked = 1
    if checked != 0:
        raise NotAcked(f"start-fresh-codex.sh: {detail}")
    code, retry, _ = fresh_codex("prompt-and-confirm", *pane, prompt, what="fallback prompt-and-confirm")
    if code != 0:
        raise NotAcked(f"start-fresh-codex.sh: {detail}; fallback prompt-and-confirm: {retry}")
    return f"prompt-and-confirm after check-fresh verified an empty fresh composer; start-fresh-codex.sh had refused: {detail}"


def prompt_for(task, head, request, report):
    return (f"Audit round {task} at head {head}: read and follow {request}. Write your report only to {report} "
            f"(no other path, never /tmp), with exactly one line `Report-Task: {task}`.")


def writable_roots():
    config = os.environ.get("MADO_CODEX_CONFIG") or os.path.expanduser("~/.codex/config.toml")
    try:
        with open(config, encoding="utf-8") as handle:
            text = handle.read()
    except OSError as exc:
        raise Refused(f"Codex config {config} is not readable ({type(exc).__name__}); cannot check the report paths") from exc
    section = re.search(r"^\[sandbox_workspace_write\][ \t]*$(.*?)(?=^\[|\Z)", text, re.M | re.S)
    array = re.search(r"^[ \t]*writable_roots[ \t]*=[ \t]*\[(.*?)\]", section.group(1), re.M | re.S) if section else None
    roots = [a or b for a, b in re.findall(r'"([^"]*)"|\'([^\']*)\'', array.group(1))] if array else []
    roots = [os.path.realpath(os.path.expanduser(r)) for r in roots if r.strip()]
    if not roots:
        raise Refused(f"no [sandbox_workspace_write] writable_roots in {config}; cannot check the report paths")
    return roots


def real_report(name, report, roots):
    if not os.path.isabs(report):
        raise Refused(f"{name} report {report} is not an absolute path")
    directory = os.path.dirname(report)
    if not os.path.isdir(directory):
        raise Refused(f"{name} report directory {directory} is not a directory")
    real = os.path.join(os.path.realpath(directory), os.path.basename(report))
    if any(real == t or real.startswith(t + os.sep) for t in ("/tmp", "/private/tmp")):
        raise Refused(f"{name} report {real} is under /tmp; no /tmp fallback (#941), use the auditor's folder under a writable root")
    if not any(real.startswith(root.rstrip(os.sep) + os.sep) for root in roots):
        raise Refused(f"{name} report {real} is outside the Codex writable roots ({', '.join(roots)})")
    writable(name, os.path.dirname(real))
    return real


def writable(name, directory):
    """#930 fix1 (gpt H2): a root prefix is not write access. Check it, then create and remove a probe file: O_EXCL
    with a per-process name never touches an existing file."""
    if not os.access(directory, os.W_OK | os.X_OK):
        raise Refused(f"{name} report directory {directory} is not writable")
    probe = os.path.join(directory, f".dispatch-audit-probe.{os.getpid()}")
    try:
        os.close(os.open(probe, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
        os.unlink(probe)
    except OSError as exc:
        raise Refused(f"{name} report directory {directory} is not writable ({type(exc).__name__})") from exc


def write_record(path, record):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(record, handle, indent=2)
        handle.write("\n")
    os.replace(tmp, path)


ADOPT_USAGE = ("usage: dispatch-audit.sh adopt <task> --worktree <wt> --branch <b> --head <sha> --gpt-request <file> "
               "--gpt-report <file> --opus-request <file> --opus-report <file> --reason <text> [--gpt-pane <p>] "
               "[--opus-pane <p>] [--only gpt|opus] [--record-dir <dir>]")
ADOPT_REQUIRED = ["--worktree", "--branch", "--head", "--gpt-request", "--gpt-report", "--opus-request", "--opus-report",
                  "--reason"]
ADOPT_OPTIONAL = ["--gpt-pane", "--opus-pane", "--only", "--record-dir"]
KIND = {"gpt-auditor": "codex", "opus-auditor": "claude"}


def parse_adopt(argv):
    if not argv or argv[0].startswith("-"):
        usage(ADOPT_USAGE)
    task, rest, opts = argv[0], argv[1:], {}
    if not SAFE_TASK.fullmatch(task):
        usage(f"dispatch-audit: invalid task {task!r}; {ADOPT_USAGE}")
    while rest:
        key = rest[0]
        if key not in ADOPT_REQUIRED + ADOPT_OPTIONAL or key in opts or len(rest) < 2 or not rest[1]:
            usage(ADOPT_USAGE)
        opts[key], rest = rest[1], rest[2:]
    if "--reason" not in opts:
        usage(f"dispatch-audit: adopt needs --reason <text> (why the prompt was sent by hand)\n{ADOPT_USAGE}")
    if any(key not in opts for key in ADOPT_REQUIRED) or opts.get("--only", "gpt") not in ("gpt", "opus"):
        usage(ADOPT_USAGE)
    if any(key in opts and not PANE.fullmatch(opts[key]) for key in ("--gpt-pane", "--opus-pane")):
        usage(ADOPT_USAGE)
    return task, opts


def flat(text):
    """i1020-fix1 (gpt M1 / opus M1): one line. Every control character and line or paragraph separator becomes one
    space, so a hand-written reason can never start a `report:`, `record:` or `dispatched` line of its own."""
    return "".join(" " if unicodedata.category(c) in ("Cc", "Zl", "Zp") else c for c in text)


def observed(name, pane, agents):
    """The one herdr entry for an auditor: on the given pane, else the one agent with the auditor's name; it must be the
    auditor's agent kind and `working` now (the hand-sent prompt started). Anything else refuses."""
    entries = [a for a in agents if isinstance(a, dict)]
    matches = [a for a in entries if a.get("pane_id") == pane] if pane else [a for a in entries if a.get("name") == name]
    if len(matches) != 1:
        where = f"pane {pane}" if pane else f"the name {name}"
        hint = "" if pane else f"; pass --{name.split('-')[0]}-pane"  # i1020-fix1 (opus L2): only when not given
        raise Refused(f"{name}: herdr agent list has no unique agent for {where} ({len(matches)} found){hint}")
    entry = matches[0]
    on = entry.get("pane_id")
    if not isinstance(on, str) or not PANE.fullmatch(on):  # i1020-fix1 (gpt M2): a pane id, like a given --<x>-pane
        raise Refused(f"{name}: herdr agent list entry for {name} has no valid pane id ({flat(repr(on))[:60]})")
    if entry.get("agent") != KIND[name]:
        raise Refused(f"{name} on {on} is a {entry.get('agent')} agent, not {KIND[name]}")
    status = entry.get("agent_status")
    if status != "working":
        state = f"is {status}" if isinstance(status, str) and status else "has no status"
        raise Refused(f"{name} on {on} {state}, not working; adopt only right after the hand-sent prompt started")
    return on


def adopt(argv):
    """#1020: record an audit prompt the delegator sent by hand. Read-only on herdr (one `agent list`); refused, with
    nothing written, unless every targeted auditor is `working` now."""
    task, opts = parse_adopt(argv)
    opts["--reason"] = flat(opts["--reason"])  # printed and stored flattened (i1020-fix1)
    if not opts["--reason"].strip():
        raise Refused("--reason is blank; say why the prompt was sent by hand")
    warn_config_override()
    head, reports = checked_inputs(opts)
    record_path, record = load_record(opts, task, head)
    only = opts.get("--only")
    targets = [n for n in AUDITORS if only is None or n.startswith(only)]
    for name in targets:
        if record["auditors"].get(name, {}).get("acked"):
            raise Refused(f"{name} already acknowledged {task} at {head}; nothing to adopt")
    try:
        agents = json.loads(herdr("agent", "list"))["result"]["agents"]
        if not isinstance(agents, list):
            raise TypeError
    except NotAcked as exc:  # no observation, no record: a refusal, never NOT DONE
        raise Refused(str(exc)) from exc
    except (KeyError, TypeError, ValueError) as exc:
        raise Refused("herdr agent list did not return an agent list") from exc
    clock = int(time.time())
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(clock))
    entries = {}
    for name in targets:
        req_key, _, pane_key = AUDITORS[name]
        pane = observed(name, opts.get(pane_key), agents)
        # Stale-report guard: a report already there and older than this second belongs to an earlier turn.
        if os.path.lexists(reports[name]) and int(os.lstat(reports[name]).st_mtime) < clock:
            raise Refused(f"{name} report {reports[name]} is older than the adopt time {stamp} (stale report); a round "
                          "writes a new report (new round ID)")
        entries[name] = {"pane": pane, "request": opts[req_key], "report": reports[name], "head": head,
                         "dispatched_at": stamp, "acked": True, "acked_at": stamp, "manual": True,
                         "manual_reason": opts["--reason"]}
    record["auditors"].update(entries)
    lines = [f"report: {name} {reports[name]}" for name in targets]
    lines += [f"adopted {task} @ {head}: {name} acknowledged by hand (manual: {opts['--reason']})" for name in targets]
    return finish(task, head, record, record_path, lines)


AUDITORS = {"gpt-auditor": ("--gpt-request", "--gpt-report", "--gpt-pane"),
            "opus-auditor": ("--opus-request", "--opus-report", "--opus-pane")}


def warn_config_override():
    if os.environ.get("MADO_CODEX_CONFIG"):  # #930 fix1 (gpt M1): a test override must never pass unnoticed.
        print(f"dispatch-audit: warning: MADO_CODEX_CONFIG={os.environ['MADO_CODEX_CONFIG']} replaces ~/.codex/config.toml "
              "for the report-root check; unset it outside tests", file=sys.stderr)


def checked_inputs(opts):
    """worktree-preconditions.sh, both requests naming the head, both report paths (real paths in a writable root)."""
    pre = subprocess.run(["bash", os.path.join(HERE, "worktree-preconditions.sh"), opts["--worktree"], "--branch",
                          opts["--branch"], "--head", opts["--head"]], text=True, capture_output=True)
    if pre.returncode != 0:
        raise Refused((pre.stderr.strip().splitlines() or ["worktree preconditions failed"])[-1])
    head = pre.stdout.split("head=")[-1].strip()
    roots = writable_roots()
    reports = {}
    for name, (req_key, rep_key, _) in AUDITORS.items():
        request = opts[req_key]
        if not os.path.isabs(request) or not os.path.isfile(request):
            raise Refused(f"{name} request {request} is not a file (absolute path)")
        with open(request, encoding="utf-8", errors="replace") as handle:
            if head not in handle.read():
                raise Refused(f"{name} request {request} does not name the head {head}")
        reports[name] = real_report(name, opts[rep_key], roots)
    return head, reports


def load_record(opts, task, head):
    """The stage-1 record for this task and head; a record for another task or head is replaced (no acknowledgment
    carries over), and only entries for this head are kept."""
    record_dir = opts.get("--record-dir") or os.path.join(os.path.realpath(os.path.expanduser("~/.mado")), "herdr", "delegator", "dispatch")
    record_path = os.path.join(record_dir, f"{task}-dispatch.json")
    record = None
    if os.path.exists(record_path):
        try:
            with open(record_path, encoding="utf-8") as handle:
                record = json.load(handle)
        except (OSError, ValueError):
            record = None
    if not isinstance(record, dict) or record.get("head") != head or record.get("task") != task:
        record = {"task": task, "worktree": os.path.realpath(opts["--worktree"]), "branch": opts["--branch"], "head": head,
                  "auditors": {}}
    record["auditors"] = {k: v for k, v in record.get("auditors", {}).items() if isinstance(v, dict) and v.get("head") == head}
    return record_path, record


def finish(task, head, record, record_path, report_lines):
    """Placeholders for auditors without an entry, done = both acknowledged, one write, then the printed result."""
    for name in AUDITORS:
        record["auditors"].setdefault(name, {"head": head, "acked": False, "reason": "not dispatched for this head"})
    record["done"] = all(record["auditors"][n].get("acked") for n in AUDITORS)
    write_record(record_path, record)
    print(f"record: {record_path}")
    for line in report_lines:
        print(line)
    missing = [n for n in AUDITORS if not record["auditors"][n].get("acked")]
    if missing:
        for name in missing:
            reason = record["auditors"][name].get("reason", "not acknowledged")
            print(f"NOT DONE {task}: {name} not acknowledged ({reason})", file=sys.stderr)
        return 1
    print(f"dispatched {task} @ {head}: gpt-auditor acknowledged, opus-auditor acknowledged")
    return 0


def main():
    if sys.argv[1:2] == ["adopt"]:
        return adopt(sys.argv[2:])
    task, opts = parse(sys.argv[1:])
    warn_config_override()
    auditors = AUDITORS
    head, reports = checked_inputs(opts)
    record_path, record = load_record(opts, task, head)
    only = opts.get("--only")
    targets = [n for n in auditors if only is None or n.startswith(only)]
    for name in targets:
        if record["auditors"].get(name, {}).get("acked"):
            raise Refused(f"{name} already acknowledged {task} at {head}; nothing to redispatch")
        if os.path.lexists(reports[name]):
            raise Refused(f"{name} report {reports[name]} already exists; a round writes a new report (new round ID)")
    for name in targets:
        req_key, rep_key, pane_key = auditors[name]
        prompt = prompt_for(task, head, opts[req_key], reports[name])
        entry = {"pane": opts[pane_key], "request": opts[req_key], "report": reports[name], "head": head,
                 "dispatched_at": now(), "acked": False}
        try:
            fallback = dispatch_gpt(opts, prompt) if name == "gpt-auditor" else dispatch_opus(opts[pane_key], prompt)
            entry.update(acked=True, acked_at=now())
            if fallback:
                entry["fallback"] = fallback  # #1046: which fallback ran
        except NotAcked as exc:
            entry["reason"] = str(exc).replace("\n", " ")
        record["auditors"][name] = entry
        record["done"] = all(record["auditors"].get(n, {}).get("acked") for n in auditors)
        write_record(record_path, record)
    return finish(task, head, record, record_path, [f"report: {name} {reports[name]}" for name in auditors])


START = timer("MADO_DISPATCH_START_SECS", "45")
FRESH_STARTUP_WAIT = timer("MADO_FRESH_STARTUP_WAIT_SECS", "60")
CONFIRM = timer("MADO_DISPATCH_CONFIRM_SECS", "20")
CLEAR = timer("MADO_DISPATCH_CLEAR_SECS", "10")
POLL = timer("MADO_DISPATCH_POLL_SECS", "0.25")
try:
    sys.exit(main())
except Refused as exc:
    print(f"dispatch-audit: refused: {str(exc).replace(chr(10), ' ')}", file=sys.stderr)
    sys.exit(2)
PY
