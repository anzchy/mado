#!/bin/bash
# dispatch-agy-audit.sh <round> --worktree <wt> --branch <b> --head <sha> --base <sha> --agy-pane <wN:pX>
#   [--agy-dir <dir>] [--record-dir <dir>]
# dispatch-agy-audit.sh <round> --check --head <sha> [--record-dir <dir>]
# #1005 stage 2 of the three-stage audit: send the persistent agy-auditor pane (an interactive agy started by
# start-agy-auditor.sh) both stage-1 reports of a round (dispatch-audit.sh, stage 1) and have it write the one final
# report. Stage 3 is `--check` (below).
# Refused (exit 2, `dispatch-agy-audit: refused: <reason>`) before any file is written or anything is typed into the pane:
#   arguments; worktree-preconditions.sh (branch, head); a base that is not a commit or not an ancestor of the head;
#   the stage-1 record <record-dir>/<round>-dispatch.json missing, unreadable, for another task or head, or not done;
#   for gpt-auditor and opus-auditor: no entry, no report path, no report file, a report older than its dispatched_at
#   (same second counts as fresh), not exactly one `Report-Task: <round>` line, not exactly one valid COUNT line, not
#   exactly one VERDICT line, or that line's head field (the hex token after `@`) not the head (at least 7 characters); an agy dir that is not an absolute, existing, writable
#   directory or that lies under /tmp; two attempts already made for this head (ask the owner); the attempt's round
#   folder or report already there without a record of another head; the pane (read-only herdr calls): `herdr agent
#   list` failing, no agy agent on it, agy not idle or done, the name agy-auditor on another pane, agy running with the
#   skip-permissions flag or with any argv other than exactly start-agy-auditor.sh's `agy --model <m> --effort <e>
#   --settings <agy dir>/agy-auditor-settings.json` (m and e: MADO_AGY_MODEL/MADO_AGY_EFFORT or their defaults), that file not the session list
#   start-agy-auditor.sh writes (references/agy-auditor-permissions.json filled with real paths for the pane's
#   workspace), a viewport under 10 rows (`pane get` scroll.viewport_rows; resize the pane), a mode in the footer (auto,
#   accept-edits, plan), a permission prompt on screen, or text in the input box. Later reads use the recent buffer
#   (`pane read --source recent`), so a prompt agy output pushed off the screen still counts.
#   Then a lost name is restored (`herdr agent rename <pane> agy-auditor`) and the conversation is cleared (`/clear`
#   typed, then Enter); refused when the screen still shows a conversation within MADO_DISPATCH_CLEAR_SECS. None of
#   these counts.
# Every keystroke (typing /clear, its Enter, typing the prompt, its Enter) is guarded (#1005 fix2): right before it,
# `herdr agent get` must show idle or done and then the visible screen (read last) must show no permission card and
# the input box holding exactly the expected text with no line or only the footer under it (for the /clear Enter, the slash
# menu with /clear highlighted). A card's default answer is Yes, so an Enter or a typed 1/2 on it approves it, and
# herdr shows file cards as done, not blocked. A card or a non-idle agy stops the dispatch with nothing more sent:
# NOT DONE, not counted when it shows at the /clear step, attempt n when it shows later. herdr has no conditional
# send, so a window remains between the last read and the keystroke: at least one herdr call plus agy's render lag,
# unbounded under load; a card in it needs agy mid-turn or a human typing in the pane (owner accepted, 2026-12-03).
# Then attempt n (1 + attempts recorded for this head; a record for another head is replaced; from here every outcome,
# including a write failure, is recorded as attempt n) writes
# <agy dir>/rounds/<round>-agy<n>/{request.md,diff.patch,prompt.txt,tree/,stage1/{gpt,opus}-{report,request}/<name>}
# (tree/ is `git archive <head>`: the head's tracked files only); the report goes to <agy dir>/reports/<round>-agy<n>.md.
# A round folder or report left by an attempt of another head is moved aside (<path>.<head7>.prev), never deleted.
# The prompt is typed with `herdr pane send-text` and submitted with one guarded Enter (never `herdr agent prompt`,
# which presses Enter whatever the screen shows). Acknowledged = within MADO_DISPATCH_START_SECS herdr shows the
# agent `working` and the conversation shows the prompt (round, head, request, report, Report-Task).
# Exit 0 prints `dispatched <round> @ <head>: agy-auditor acknowledged (attempt n of 2)`, `report: agy-auditor <path>`
# and `report-task: <round>-agy<n>`; exit 1 prints `NOT DONE <round>: agy-auditor not acknowledged (<reason>)`.
# Every attempt is kept in <record-dir>/<round>-final-dispatch.json. Stage-1 verdicts and COUNT lines are never printed.
# --check (#1005 WI-4, read-only, no herdr): judges only the latest attempt recorded for --head and its report, never a
# stage-1 record or report, and never the attempt's ack flag. Valid = the report exists, its mtime is not before the
# attempt's dispatched_at (same second counts), exactly one `Report-Task: <round>-agy<n>` line, exactly one VERDICT line
# whose head field (after `@`) is the head, exactly one valid COUNT line, exactly one STAGE1 line `STAGE1 gpt=<basename> opus=<basename>` of
# the stored stage-1 reports. Run it after the listener reports the pane's turn ended. Exit 0: `final <round> @ <head7>:
# <COUNT line>` and `verdict: <VERDICT line>`. Exit 1 on stderr: `NOT DONE <round>: agy-auditor report <reason>; retry
# once with dispatch-agy-audit.sh` after attempt 1, `...; stop and ask the owner` after attempt 2. Exit 2: usage, or no
# attempt for that head (`refused: no agy-auditor dispatch for <round> at <head>`).
# python3 -B writes no bytecode cache (Xcode's python3 would write one under $HOME/Library/Caches), so --check writes nothing.
MADO_DISPATCH_DIR=$(cd "$(dirname "$0")" && pwd -P) exec python3 -B - "$@" <<'PY'
import calendar
import json
import os
import re
import subprocess
import sys
import time

HERE = os.environ["MADO_DISPATCH_DIR"]
sys.path.insert(0, HERE)
import agy_settings  # noqa: E402  (scripts/agy_settings.py, shared with start-agy-auditor.sh)
SKILL = os.path.dirname(HERE)
REQUEST_TEMPLATE = os.path.join(SKILL, "references", "templates", "agy-synthesis-request.md")
SETTINGS_TEMPLATE = os.path.join(SKILL, "references", "agy-auditor-permissions.json")
AGENT = "agy-auditor"
SKIP_FLAG = "--dangerously-" + "skip-permissions"
RULE = re.compile(r"^\s*─{3,}\s*$")
MODE = re.compile(r"(?:^|\s)(auto|accept-edits|plan) · ")
# Permission cards as live agy 1.5.23 draws them (fix2 probe): file read, file write, command. The slash menu's own
# `↑/↓ Navigate · enter Select` line is not a card.
CARD = re.compile(r"^\s*(?:>\s*)?[0-9]\.\s+(?:Yes|No)\b|Requesting permission|Allow (?:access to|creation of) this file\?"
                  r"|Run this command\?|↑/↓ Navigate(?! · enter Select)|Navigate · tab Amend|· f full diff")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# #1019: a long prompt wraps over many box rows on a narrow pane. fix1 (M2): only verified framing is removed, never a
# character of the text: the outer `│` columns of a framed box (every row framed or none), the prompt marker `>` of the
# first row at column c, and columns c and c+1 of every continuation row, which must all be glyph rows (`>` at c) or all
# indent rows (blank). Anything else is ambiguous (None): never empty, never equal to a prompt.
FRAME = "\u2502"
MARKER = re.compile(r"(\s*)>(?: |$)")


def box_text(rows):
    """The text in agy's input-box rows (payloads joined by a space; "" for an empty box, every row a bare `>`), or None
    when the layout is ambiguous: no marker on the first row, a half-framed box, a continuation row that is neither a
    glyph nor an indent row, glyph and indent rows mixed, or a blank or bare-`>` row among text rows. Trailing blank
    rows are box padding."""
    rows = [row.rstrip() for row in rows]
    while rows and not rows[-1].strip():
        rows.pop()
    if not rows:
        return ""  # Live agy can draw a genuinely empty box with no `>` marker.
    if rows[0].lstrip().startswith(FRAME):
        if not all(len(row.strip()) >= 2 and row.lstrip().startswith(FRAME) and row.endswith(FRAME) for row in rows):
            return None
        rows = [row.lstrip()[1:-1].rstrip() for row in rows]
    first = MARKER.match(rows[0])
    if not first:
        return None
    col = len(first.group(1))
    payloads, kinds = [rows[0][col + 2:]], set()
    for row in rows[1:]:
        if not row[:col].strip() and row[col:col + 1] == ">" and row[col + 1:col + 2] in ("", " "):
            kinds.add("glyph")
        elif not row[:col + 2].strip():
            kinds.add("indent")
        else:
            return None
        payloads.append(row[col + 2:])
    if len(kinds) > 1:
        return None
    if not any(payload.strip() for payload in payloads):
        return ""
    if not all(payload.strip() for payload in payloads):
        return None
    return " ".join(payload.strip() for payload in payloads)


def squash(text):
    """Text with whitespace removed (only whitespace, fix1): what a wrapped box is compared by."""
    return re.sub(r"\s+", "", text)


USAGE = ("usage: dispatch-agy-audit.sh <round> --worktree <wt> --branch <b> --head <sha> --base <sha> --agy-pane <wN:pX> "
         "[--agy-dir <dir>] [--record-dir <dir>]\n"
         "usage: dispatch-agy-audit.sh <round> --check --head <sha> [--record-dir <dir>]")
REQUIRED = ["--worktree", "--branch", "--head", "--base", "--agy-pane"]
OPTIONAL = ["--agy-dir", "--record-dir"]
SAFE_ROUND = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
PANE = re.compile(r"w[0-9]+:p[A-Za-z0-9]+")
COUNT = re.compile(r"^COUNT\s+C(\d+) H(\d+) M(\d+) L(\d+)\s+BLOCKING C(\d+) H(\d+)\s*$")
AUDITORS = (("gpt-auditor", "gpt"), ("opus-auditor", "opus"))
MAX_ATTEMPTS = 2
GIT_ENV = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}


class Refused(Exception):
    pass


class NotAcked(Exception):
    pass


class Stopped(NotAcked):
    """A permission card (or a non-idle agy) seen right before a keystroke: nothing more is sent."""


def usage(message=USAGE):
    print(message, file=sys.stderr)
    sys.exit(2)


def timer(name, default):
    raw = os.environ.get(name, default)
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", raw) or not 0 < float(raw) <= 300:
        usage(f"dispatch-agy-audit: invalid {name}")
    return float(raw)


def parse(argv):
    if not argv or argv[0].startswith("-"):
        usage()
    rnd, rest, opts = argv[0], argv[1:], {}
    if not SAFE_ROUND.fullmatch(rnd):
        usage(f"dispatch-agy-audit: invalid round {rnd!r}\n{USAGE}")
    if "--check" in rest:
        rest = list(rest)
        rest.remove("--check")
        while rest:
            key = rest[0]
            if key not in ("--head", "--record-dir") or key in opts or len(rest) < 2 or not rest[1] or rest[1].startswith("-"):
                usage()
            opts[key], rest = rest[1], rest[2:]
        if "--head" not in opts:
            usage()
        return rnd, opts, True
    while rest:
        key = rest[0]
        if key not in REQUIRED + OPTIONAL or key in opts or len(rest) < 2 or not rest[1]:
            usage()
        opts[key], rest = rest[1], rest[2:]
    if any(key not in opts for key in REQUIRED) or not PANE.fullmatch(opts["--agy-pane"]):
        usage()
    return rnd, opts, False


def iso(secs):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(secs))


def git(wt, *args):
    return subprocess.run(["git", "-C", wt, *args], text=True, capture_output=True, env=GIT_ENV)


def under_tmp(path):
    return any(path == t or path.startswith(t + os.sep) for t in ("/tmp", "/private/tmp"))


def mado_root():
    return os.path.realpath(os.path.expanduser("~/.mado"))


def read_json(path, what):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError as exc:
        raise Refused(f"no {what} {path}") from exc
    except (OSError, ValueError, UnicodeDecodeError) as exc:
        raise Refused(f"{what} {path} is not readable JSON ({type(exc).__name__})") from exc


def check_base(wt, base, head):
    found = git(wt, "rev-parse", "--verify", "--quiet", f"{base}^{{commit}}")
    if found.returncode != 0 or not found.stdout.strip():
        raise Refused(f"base {base} is not a commit in {wt}")
    full = found.stdout.strip()
    if git(wt, "merge-base", "--is-ancestor", full, head).returncode != 0:
        raise Refused(f"base {full} is not an ancestor of head {head}")
    return full


def verdict_problem(lines, head):
    """Exactly one VERDICT line whose head field (the hex token after the first `@`) is a prefix of the head, at least
    seven characters; head7 elsewhere on the line (a range field) or in the report does not count. None when valid."""
    verdicts = [line for line in lines if re.match(r"VERDICT\b", line)]
    if len(verdicts) != 1:
        return f"has {len(verdicts)} VERDICT lines, not exactly one"
    field = re.search(r"@\s*([0-9a-f]+)", verdicts[0])
    if not field or len(field.group(1)) < 7 or not head.startswith(field.group(1)):
        return f"VERDICT line does not name the head {head[:7]} in its head field (`@ <head7>`)"
    return None


def stage1_report(rnd, head, name, entry):
    """The stage-1 report of one auditor, valid for this round and head; returns (report, request) real paths."""
    if not isinstance(entry, dict):
        raise Refused(f"the stage-1 record has no {name} entry")
    report = entry.get("report")
    if not isinstance(report, str) or not report:
        raise Refused(f"{name} report path is missing in the stage-1 record")
    if not os.path.isabs(report) or not os.path.isfile(report):
        raise Refused(f"{name} report {report} is not a file (absolute path)")
    report = os.path.realpath(report)
    try:
        since = calendar.timegm(time.strptime(entry.get("dispatched_at", ""), "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError) as exc:
        raise Refused(f"{name} has no valid dispatched_at in the stage-1 record") from exc
    if int(os.stat(report).st_mtime) < since:
        raise Refused(f"{name} report {report} is older than its dispatched_at {iso(since)} (stale mtime)")
    with open(report, encoding="utf-8", errors="replace") as handle:
        lines = handle.read().splitlines()
    tasks = sum(1 for line in lines if re.fullmatch(rf"Report-Task: {re.escape(rnd)}\s*", line))
    if tasks != 1:
        raise Refused(f"{name} report {report} has {tasks} `Report-Task: {rnd}` lines, not exactly one")
    count_lines = [line for line in lines if re.match(r"COUNT\b", line)]
    if len(count_lines) != 1 or not COUNT.match(count_lines[0]):
        raise Refused(f"{name} report {report} does not have exactly one valid COUNT line ({len(count_lines)} COUNT lines)")
    problem = verdict_problem(lines, head)
    if problem:
        raise Refused(f"{name} report {report} {problem}")
    request = entry.get("request")
    if not isinstance(request, str) or not os.path.isabs(request) or not os.path.isfile(request):
        raise Refused(f"{name} audit request {request} in the stage-1 record is not a file (absolute path)")
    return report, os.path.realpath(request)


def agy_dir(given):
    path = given if given is not None else os.path.join(mado_root(), "herdr", "agy-auditor")
    if not os.path.isabs(path):
        raise Refused(f"agy dir {path} is not an absolute path")
    if not os.path.isdir(path):
        raise Refused(f"agy dir {path} is not a directory")
    real = os.path.realpath(path)
    if under_tmp(real):
        raise Refused(f"agy dir {real} is under /tmp; no /tmp fallback, use the agy-auditor folder")
    if not os.access(real, os.W_OK | os.X_OK):
        raise Refused(f"agy dir {real} is not writable")
    probe = os.path.join(real, f".dispatch-agy-audit-probe.{os.getpid()}")
    try:
        os.close(os.open(probe, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
        os.unlink(probe)
    except OSError as exc:
        raise Refused(f"agy dir {real} is not writable ({type(exc).__name__})") from exc
    return real


def names(directory, rnd, n):
    rounds = os.path.join(directory, "rounds", f"{rnd}-agy{n}")
    return {"round": rounds, "request": os.path.join(rounds, "request.md"), "diff": os.path.join(rounds, "diff.patch"),
            "prompt": os.path.join(rounds, "prompt.txt"), "tree": os.path.join(rounds, "tree"),
            "report": os.path.join(directory, "reports", f"{rnd}-agy{n}.md")}


def run_herdr(args, error, timeout=20):
    try:
        result = subprocess.run(["herdr", *args], text=True, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired, UnicodeDecodeError) as exc:
        raise error(f"herdr {' '.join(args[:2])} unavailable ({type(exc).__name__})") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:160]
        raise error(f"herdr {' '.join(args[:2])} failed ({detail or result.returncode})")
    return result.stdout


def herdr_json(args, error=Refused, timeout=20):
    try:
        return json.loads(run_herdr(args, error, timeout=timeout))["result"]
    except (KeyError, TypeError, ValueError) as exc:
        raise error(f"herdr {' '.join(args[:2])} output is not readable") from exc


class Screen:
    """The visible agy screen: conversation lines above the input box, the input box text, and an optional footer."""

    def __init__(self, text):
        lines = [line.rstrip() for line in ANSI.sub("", text).splitlines()]
        while lines and not lines[-1].strip():
            lines.pop()
        self.lines = lines
        self.footer = lines[-1] if lines else ""
        rules = [i for i, line in enumerate(lines) if RULE.match(line)]
        if len(rules) >= 2:
            top, bottom = rules[-2], rules[-1]
            self.above = lines[:top]
            rows = lines[top + 1:bottom]
            text = box_text(rows)
            # An ambiguous box is text, never empty (fix1): it holds something this parser cannot vouch for.
            self.readable = text is not None
            self.input = text if text is not None else (" ".join(row.strip() for row in rows if row.strip())
                                                        or "<an input box this parser cannot read>")
            self.has_box = True
            self.below = lines[bottom + 1:]
        else:
            self.above, self.input, self.has_box, self.below, self.readable = lines, "", False, [], False

    def prompts(self):
        """`> ` lines above the input box, except a card's highlighted `> 1. Yes, …` option."""
        return [line for line in self.above if line.lstrip().startswith(">") and not CARD.search(line)]

    def shows(self, want):
        """Match one complete submitted block, never a suffix starting at a continuation marker. The block starts
        at `> ` and includes all adjacent glyph or indent continuation rows. A card makes the screen ineligible."""
        want = squash(want)
        if self.card():
            return False
        i = 0
        while i < len(self.above):
            if not MARKER.match(self.above[i]):
                i += 1
                continue
            j = i + 1
            while j < len(self.above) and (MARKER.match(self.above[j]) or self.above[j].startswith("  ")):
                j += 1
            text = box_text(self.above[i:j])
            if text is not None and squash(text) == want:
                return True
            i = j
        return False

    def mode(self):
        m = MODE.search(self.footer)
        return m.group(1) if m else None

    def busy(self):
        return "esc to cancel" in self.footer

    def card(self):
        return any(CARD.search(line) for line in self.lines)

    def ready(self, want):
        """The input box holds exactly `want` (whitespace and verified framing aside, box_text(): agy wraps, #1019) and nothing is under it or only the footer (blank
        lines aside), or, for a typed slash command, agy's slash menu: that command highlighted first, then only other
        command rows and blank lines, then the menu's navigation line. A card replaces the box, so any other
        line under the box means it is not safe to press a key."""
        if not self.has_box or not self.readable or squash(self.input) != squash(want) or self.card():
            return False
        # agy 1.5.30+ hides the footer while the box holds text. Keep /clear's menu check below.
        if not self.below:
            return not want.startswith("/")
        # The i1136 deterministic timing probes use the literal `footer` as their footer placeholder.
        if not (self.below[-1].lstrip().startswith(("? for shortcuts", "esc to cancel"))
                or self.below[-1].strip() == "footer"):
            return False
        # agy's live slash menu (#1007): the highlighted row, other command rows, a blank line, the navigation line.
        rows = [line for line in self.below[:-1] if line.strip()]
        if not rows:
            return not self.busy()
        return (want.startswith("/") and len(rows) >= 2 and re.match(rf"\s*>\s*{re.escape(want)}\s", rows[0]) is not None
                and re.fullmatch(r"\s*↑/↓ Navigate · enter Select\b.*", rows[-1]) is not None
                and all(re.match(r"\s+/\S", line) for line in rows[1:-1]))


def screen(pane, error, source="recent", timeout=20):
    """`visible` is what the pane shows now; `recent` adds the scrollback, where a long prompt or agy's first output
    lines may have scrolled to (/clear empties both)."""
    extra = ["--lines", str(RECENT_LINES)] if source == "recent" else []
    return Screen(run_herdr(["pane", "read", pane, "--source", source, *extra], error, timeout=timeout))


def expected_settings(directory, workspace):
    try:
        return agy_settings.fill_settings(SETTINGS_TEMPLATE, directory, workspace)
    except ValueError as exc:
        raise Refused(str(exc)) from exc


def check_pane(pane, directory):
    """Read-only: the pane holds an idle agy-auditor started by start-agy-auditor.sh with the session list unchanged.
    Returns whether the name must be restored."""
    agents = herdr_json(["agent", "list"]).get("agents")
    if not isinstance(agents, list):
        raise Refused("herdr agent list output is not readable")
    on_pane = [a for a in agents if isinstance(a, dict) and a.get("pane_id") == pane]
    if not on_pane:
        raise Refused(f"pane {pane} has no agy agent; start it with start-agy-auditor.sh {pane}")
    entry = on_pane[0]
    if entry.get("agent") != "agy":
        raise Refused(f"pane {pane} runs {entry.get('agent')} ({entry.get('name')}), not agy; it is not the agy-auditor pane")
    status = entry.get("agent_status")
    if status not in ("idle", "done"):
        raise Refused(f"agy-auditor on {pane} is {status}, not idle; wait for its turn to end (it does not count as an attempt)")
    others = [a.get("pane_id") for a in agents if isinstance(a, dict) and a.get("name") == AGENT and a.get("pane_id") != pane]
    if others:
        raise Refused(f"the agent name {AGENT} is on {others[0]}, not on {pane}; fix the names first")
    try:
        argv = herdr_json(["pane", "process-info", "--pane", pane])["process_info"]["foreground_processes"][0]["argv"]
    except (KeyError, IndexError, TypeError) as exc:
        raise Refused(f"herdr pane process-info has no argv for {pane}") from exc
    argv = [str(a) for a in argv]
    if SKIP_FLAG in argv:
        raise Refused(f"agy on {pane} runs with {SKIP_FLAG}; quit it and start it with start-agy-auditor.sh {pane}")
    settings = agy_settings.settings_path(directory)
    want = agy_settings.expected_argv(directory)
    if argv != want:
        raise Refused(f"agy on {pane} does not run with exactly the start helper's argv ({' '.join(want)}; it runs "
                      f"{' '.join(argv)}); quit it and start it with start-agy-auditor.sh {pane}")
    info = herdr_json(["pane", "get", pane]).get("pane") or {}
    cwd = info.get("foreground_cwd") or info.get("cwd")
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        raise Refused(f"pane {pane} has no absolute working directory")
    try:
        with open(settings, encoding="utf-8") as handle:
            current = json.load(handle)
    except (OSError, ValueError, UnicodeDecodeError) as exc:
        raise Refused(f"the agy-auditor settings {settings} are not readable ({type(exc).__name__}); restart with "
                      f"start-agy-auditor.sh {pane}") from exc
    if current != expected_settings(directory, os.path.realpath(cwd)):
        raise Refused(f"the agy-auditor settings {settings} are not the session list start-agy-auditor.sh writes for "
                      f"{os.path.realpath(cwd)}; quit agy and start it again with start-agy-auditor.sh {pane}")
    rows = (info.get("scroll") or {}).get("viewport_rows")
    if isinstance(rows, int) and rows < MIN_ROWS:
        raise Refused(f"pane {pane} shows {rows} rows; agy needs at least {MIN_ROWS} to draw its input box and a permission "
                      f"prompt. Enlarge it, e.g. herdr pane resize --pane {pane} --direction up --amount 0.3, or herdr pane "
                      f"zoom {pane}")
    view = screen(pane, Refused, "visible")
    if view.mode():
        raise Refused(f"agy on {pane} is in {view.mode()} mode (footer `{view.footer.strip()}`); press Shift+Tab until the "
                      "footer shows no mode, so the session list applies")
    if view.card():
        raise Refused(f"a permission prompt is waiting on {pane}; answer it by hand (never with Enter here)")
    if not view.has_box:
        raise Refused(f"no agy input box on the {pane} screen")
    if view.input:
        raise Refused(f"the agy input box on {pane} has text ({view.input[:40]!r}); clear it by hand")
    return entry.get("name") != AGENT


def wait(pane, deadline, done):
    """Return the newest completed screen and last observed status for diagnostics only.
    They can come from different moments; status can be stale and never proves current state.
    A deadline always refuses, even if those observations would otherwise satisfy done.
    """
    def left():
        return deadline - time.monotonic()

    last_view, last_status = Screen(""), None
    while True:
        if left() <= 0:
            return last_view, last_status, False
        try:
            view = screen(pane, NotAcked, timeout=min(20, left()))
            last_view = view
            if left() <= 0:
                return last_view, last_status, False
            status = herdr_json(["agent", "get", AGENT], NotAcked, timeout=min(20, left())).get("agent", {}).get("agent_status")
            last_status = status
        except NotAcked:
            if left() <= 0:
                return last_view, last_status, False
            raise
        if left() <= 0:
            return last_view, last_status, False
        if done(view, status):
            return view, status, True
        time.sleep(min(POLL, max(0, left())))


def guarded(pane, keys, want, timeout, what):
    """Send one herdr keystroke call (`pane send-text`/`send-keys`) only when reads made right before it show agy idle
    or done (`agent get`) and then, read last, the visible screen with the input box holding exactly `want` and no line
    or only the footer under it (or the slash menu with `want` highlighted). A permission card or a non-idle agy stops it:
    Stopped, nothing more is sent. herdr has no conditional send, so a window remains between the screen read and the
    keystroke: at least one herdr call plus agy's render lag, unbounded under load (#1005 fix2/fix3)."""
    deadline = time.monotonic() + timeout
    shown = f"`{want}`" + (" with it highlighted in the slash menu" if want.startswith("/") else "") if want else "empty"

    def left():
        return deadline - time.monotonic()

    def expired():
        raise NotAcked(f"the agy input box on {pane} was not {shown} with only the footer under it within {timeout:g}s; "
                       f"{what} not sent")

    while True:
        if left() <= 0:
            expired()
        try:
            status = herdr_json(["agent", "get", AGENT], NotAcked, timeout=min(20, left())).get("agent", {}).get("agent_status")
            if left() <= 0:
                expired()
            view = screen(pane, NotAcked, "visible", timeout=min(20, left()))
        except NotAcked:
            if left() <= 0:
                expired()
            raise
        if left() <= 0:
            expired()
        if view.card():
            raise Stopped(f"a permission prompt appeared on {pane} before {what}; nothing more sent (answer it by hand, "
                          "never with Enter)")
        if status not in ("idle", "done"):
            raise Stopped(f"agy-auditor on {pane} turned {status} before {what}; nothing more sent")
        if view.ready(want):
            try:
                run_herdr(["pane", *keys], NotAcked, timeout=min(20, left()))
            except NotAcked:
                if left() <= 0:
                    expired()
                raise
            return
        time.sleep(min(POLL, max(0, left())))


def clear(pane, rename):
    try:
        if rename:
            run_herdr(["agent", "rename", pane, AGENT], NotAcked)
        guarded(pane, ["send-text", pane, "/clear"], "", CLEAR, "typing /clear")
        guarded(pane, ["send-keys", pane, "Enter"], "/clear", CLEAR, "the /clear Enter")
        # Cleared = no prompt left in the recent buffer (/clear empties it, so an old card above an old prompt is gone).
        view, status, ok = wait(pane, time.monotonic() + CLEAR, lambda v, st: not v.prompts() and (
            v.card() or (not v.input and not v.busy() and v.has_box and st in ("idle", "done"))))
    except Stopped:
        raise
    except NotAcked as exc:
        raise Refused(f"cannot clear the agy-auditor conversation on {pane}: {exc}") from exc
    if ok and view.card():
        raise Stopped(f"a permission prompt appeared on {pane} after /clear; nothing more sent (answer it by hand, never "
                      "with Enter)")
    if not ok:
        raise Refused(f"/clear did not empty the agy-auditor conversation on {pane} within {CLEAR:g}s (status {status}); "
                      "nothing was sent")


def send(pane, prompt):
    """Type the prompt and press Enter, each keystroke guarded (never `herdr agent prompt`: it presses Enter whatever
    the screen shows, and herdr shows a file card as done, so its blocked check does not see it; fix2 probe)."""
    guarded(pane, ["send-text", pane, prompt], "", START, "typing the prompt")
    guarded(pane, ["send-keys", pane, "Enter"], prompt, START, "the prompt's Enter")
    view, status, ok = wait(pane, time.monotonic() + START,
                            lambda v, st: v.card() or (st == "working" and v.shows(prompt)))
    if view.card():
        raise NotAcked(f"a permission prompt is waiting on {pane} (status {status}); answer it by hand (never with Enter) "
                       "or press Escape")
    if ok:
        return
    if not view.shows(prompt):
        raise NotAcked(f"the conversation on {pane} does not show the prompt within {START:g}s (status {status})")
    raise NotAcked(f"agy-auditor did not reach working within {START:g}s (status {status})")


def snapshot_tree(wt, head, dest):
    os.makedirs(dest)
    archive = subprocess.Popen(["git", "-C", wt, "archive", "--format=tar", head], stdout=subprocess.PIPE, env=GIT_ENV)
    extract = subprocess.run(["tar", "-x", "-f", "-", "-C", dest], stdin=archive.stdout, capture_output=True)
    archive.stdout.close()
    if archive.wait() != 0 or extract.returncode != 0:
        raise Refused(f"git archive {head} into {dest} failed: {extract.stderr.decode(errors='replace').strip()[:120]}")


def copy(src, dest):
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with open(src, "rb") as handle:
        data = handle.read()
    with open(dest, "wb") as handle:
        handle.write(data)


def fill(template, values, what):
    def one(match):
        if match.group(1) not in values:
            raise Refused(f"{what} has an unknown placeholder {match.group(0)}")
        return values[match.group(1)]
    return re.sub(r"\{\{([A-Z_]+)\}\}", one, template)


def diff_text(wt, base, head):
    parts = []
    for args in (["log", "--no-color", "--stat", "--no-ext-diff", "--no-textconv", f"{base}..{head}"],
                 ["diff", "--no-color", "--no-ext-diff", "--no-textconv", base, head]):
        result = git(wt, "-c", "diff.external=", *args)
        if result.returncode != 0:
            raise Refused(f"git {args[0]} {base}..{head} failed in {wt}: {result.stderr.strip()[:120]}")
        parts.append(result.stdout)
    return "".join(parts)


def move_aside(paths, tag):
    for path in paths:
        if not os.path.lexists(path):
            continue
        dest, k = f"{path}.{tag}.prev", 1
        while os.path.lexists(dest):
            dest, k = f"{path}.{tag}.prev{k}", k + 1
        os.replace(path, dest)


def write(path, text):
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(text)
    os.replace(tmp, path)


def report_problem(attempt, rnd, head):
    """None when the attempt's report is valid, else the reason it is not."""
    report, task = attempt.get("report") or "", attempt.get("report_task") or ""
    if not os.path.isfile(report):
        return f"{report or '(no report path)'} is missing"
    try:
        since = calendar.timegm(time.strptime(attempt.get("dispatched_at", ""), "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError):
        return "has no valid dispatched_at in the record"
    if int(os.stat(report).st_mtime) < since:
        return f"{report} is older than its dispatch ({attempt.get('dispatched_at')})"
    with open(report, encoding="utf-8", errors="replace") as handle:
        lines = handle.read().splitlines()
    tasks = sum(1 for line in lines if re.fullmatch(rf"Report-Task: {re.escape(task)}\s*", line))
    if tasks != 1:
        return f"{report} has {tasks} `Report-Task: {task}` lines, not exactly one"
    problem = verdict_problem(lines, head)
    if problem:
        return f"{report} {problem}"
    counts = [line for line in lines if re.match(r"COUNT\b", line)]
    if len(counts) != 1 or not COUNT.match(counts[0]):
        return f"{report} does not have exactly one valid COUNT line ({len(counts)} COUNT lines)"
    stage1 = attempt.get("stage1") if isinstance(attempt.get("stage1"), dict) else {}
    gpt, opus = (os.path.basename(stage1.get(k) or "") for k in ("gpt", "opus"))
    stage_lines = [line for line in lines if re.match(r"STAGE1\b", line)]
    want = f"STAGE1 gpt={gpt} opus={opus}"
    if len(stage_lines) != 1 or not gpt or not opus or stage_lines[0].rstrip() != want:
        return f"{report} does not have exactly one STAGE1 line `{want}`"
    return None


def check(rnd, opts):
    head = opts["--head"]
    record_dir = opts.get("--record-dir") or os.path.join(mado_root(), "herdr", "delegator", "dispatch")
    final_path = os.path.join(record_dir, f"{rnd}-final-dispatch.json")
    missing = f"no agy-auditor dispatch for {rnd} at {head}"
    try:
        with open(final_path, encoding="utf-8") as handle:
            record = json.load(handle)
    except FileNotFoundError as exc:
        raise Refused(missing) from exc
    except (OSError, ValueError, UnicodeDecodeError) as exc:
        raise Refused(f"{missing}: {final_path} is not readable JSON ({type(exc).__name__})") from exc
    attempts = record.get("attempts") if isinstance(record, dict) and isinstance(record.get("attempts"), list) else []
    attempts = [a for a in attempts if isinstance(a, dict) and a.get("head") == head]
    if not attempts:
        raise Refused(missing)
    latest, n = attempts[-1], len(attempts)
    report = latest.get("report") or ""
    problem = report_problem(latest, rnd, head)
    if problem is None:
        with open(report, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
        count = next(line for line in lines if re.match(r"COUNT\b", line)).rstrip()
        verdict = next(line for line in lines if re.match(r"VERDICT\b", line)).rstrip()
        print(f"final {rnd} @ {head[:7]}: {count}")
        print(f"verdict: {verdict}")
        return 0
    tail = "retry once with dispatch-agy-audit.sh" if n < MAX_ATTEMPTS else "stop and ask the owner"
    print(f"NOT DONE {rnd}: agy-auditor report {problem.replace(chr(10), ' ')}; {tail}", file=sys.stderr)
    return 1


def main():
    rnd, opts, check_mode = parse(sys.argv[1:])
    if check_mode:
        return check(rnd, opts)
    wt, pane = opts["--worktree"], opts["--agy-pane"]
    pre = subprocess.run(["bash", os.path.join(HERE, "worktree-preconditions.sh"), wt, "--branch", opts["--branch"],
                          "--head", opts["--head"]], text=True, capture_output=True)
    if pre.returncode != 0:
        raise Refused((pre.stderr.strip().splitlines() or ["worktree preconditions failed"])[-1])
    head = pre.stdout.strip().split("head=")[-1].strip()
    wt = os.path.realpath(wt)
    base = check_base(wt, opts["--base"], head)

    record_dir = opts.get("--record-dir") or os.path.join(mado_root(), "herdr", "delegator", "dispatch")
    stage1_path = os.path.join(record_dir, f"{rnd}-dispatch.json")
    stage1 = read_json(stage1_path, "stage-1 record")
    if not isinstance(stage1, dict):
        raise Refused(f"stage-1 record {stage1_path} is not an object")
    if stage1.get("task") != rnd:
        raise Refused(f"stage-1 record {stage1_path} is for task {stage1.get('task')!r}, not {rnd}")
    if stage1.get("head") != head:
        raise Refused(f"stage-1 record {stage1_path} is for head {stage1.get('head')}, not {head}")
    if stage1.get("done") is not True:
        raise Refused(f"stage-1 record {stage1_path} is not done (done={stage1.get('done')!r}); finish stage 1 first")
    auditors = stage1.get("auditors") if isinstance(stage1.get("auditors"), dict) else {}
    stage1_reports, requests = {}, {}
    for name, short in AUDITORS:
        stage1_reports[short], requests[short] = stage1_report(rnd, head, name, auditors.get(name))

    directory = agy_dir(opts.get("--agy-dir"))
    final_path = os.path.join(record_dir, f"{rnd}-final-dispatch.json")
    old = None
    if os.path.exists(final_path):
        try:
            with open(final_path, encoding="utf-8") as handle:
                old = json.load(handle)
        except (OSError, ValueError):
            old = None
    old_attempts = old.get("attempts", []) if isinstance(old, dict) and isinstance(old.get("attempts"), list) else []
    old_attempts = [a for a in old_attempts if isinstance(a, dict)]
    attempts = [a for a in old_attempts if a.get("head") == head]
    if len(attempts) >= MAX_ATTEMPTS:
        raise Refused(f"{MAX_ATTEMPTS} agy-auditor attempts already made for {rnd} at {head}; stop and ask the owner")
    n = len(attempts) + 1
    task = f"{rnd}-agy{n}"
    paths = names(directory, rnd, n)
    leftovers = [paths[k] for k in ("round", "report") if os.path.lexists(paths[k])]
    tag = next((str(a.get("head", ""))[:7] for a in old_attempts if a.get("report_task") == task and a.get("head") != head), "")
    if leftovers and not tag:
        raise Refused(f"{leftovers[0]} already exists and no attempt of another head recorded it; a new attempt writes a "
                      "new round folder and report, so move it aside by hand")
    rename = check_pane(pane, directory)

    # Everything below the pane check is computed before the first write, so a template error writes nothing.
    values = {"ROUND": rnd, "HEAD": head, "BASE": base, "TREE": paths["tree"], "DIFF": paths["diff"],
              "REPORT": paths["report"], "REPORT_TASK": task}
    copies = {}
    for short in ("gpt", "opus"):
        copies[f"{short}-report"] = (stage1_reports[short], os.path.join(paths["round"], "stage1", f"{short}-report",
                                                                         os.path.basename(stage1_reports[short])))
        copies[f"{short}-request"] = (requests[short], os.path.join(paths["round"], "stage1", f"{short}-request",
                                                                    os.path.basename(requests[short])))
    values.update(GPT_REPORT=copies["gpt-report"][1], OPUS_REPORT=copies["opus-report"][1],
                  AUDIT_REQUEST=copies["gpt-request"][1], OPUS_AUDIT_REQUEST=copies["opus-request"][1])
    with open(REQUEST_TEMPLATE, encoding="utf-8") as handle:
        request_text = fill(handle.read(), values, "the synthesis template")
    patch = diff_text(wt, base, head)
    prompt = (f"Final audit round {rnd} at head {head}: read and follow {paths['request']} with the file read tool "
              f"(no shell commands). Write your report only to {paths['report']}, with exactly one line "
              f"Report-Task: {task}.")

    try:
        clear(pane, rename)
    except Stopped as exc:
        # Before attempt n: no round file, no record; the pane needs a human (#1005 fix2).
        print(f"NOT DONE {rnd}: agy-auditor not acknowledged ({exc}; not counted as an attempt)".replace("\n", " "),
              file=sys.stderr)
        return 1
    entry = {"head": head, "report": paths["report"], "report_task": task,
             "stage1": {"gpt": stage1_reports["gpt"], "opus": stage1_reports["opus"]},
             "round_dir": paths["round"], "request": paths["request"], "diff": paths["diff"], "tree": paths["tree"],
             "prompt": paths["prompt"], "pane": pane, "acked": False}
    # From here on every outcome is attempt n in the record (#1005 fix2, opus M3): a write failure after /clear is
    # NOT DONE with its reason, and the partial round folder belongs to that recorded attempt.
    try:
        if leftovers:
            move_aside(leftovers, tag)
        os.makedirs(os.path.join(directory, "reports"), exist_ok=True)
        snapshot_tree(wt, head, paths["tree"])
        for src, dest in copies.values():
            copy(src, dest)
        write(paths["diff"], patch)
        write(paths["request"], request_text)
        write(paths["prompt"], prompt)
    except (OSError, Refused) as exc:
        detail = (f"{exc.strerror or exc}: {exc.filename}" if isinstance(exc, OSError) and exc.filename else str(exc))
        entry.update(dispatched_at=iso(int(time.time())),
                     reason=f"writing the round inputs failed after /clear, nothing was typed ({detail})".replace("\n", " "))
    else:
        entry["dispatched_at"] = iso(int(time.time()))
        try:
            send(pane, prompt)
            entry.update(acked=True, acked_at=iso(int(time.time())))
        except NotAcked as exc:
            entry["reason"] = str(exc).replace("\n", " ")
    record = {"task": rnd, "head": head, "worktree": wt, "branch": opts["--branch"], "attempts": attempts + [entry]}
    os.makedirs(record_dir, exist_ok=True)
    write(final_path, json.dumps(record, indent=2) + "\n")
    if not entry["acked"]:
        print(f"NOT DONE {rnd}: agy-auditor not acknowledged ({entry['reason']})", file=sys.stderr)
        return 1
    print(f"dispatched {rnd} @ {head}: agy-auditor acknowledged (attempt {n} of {MAX_ATTEMPTS})")
    print(f"report: agy-auditor {paths['report']}")
    print(f"report-task: {task}")
    return 0


START = timer("MADO_DISPATCH_START_SECS", "45")
CLEAR = timer("MADO_DISPATCH_CLEAR_SECS", "20")
POLL = timer("MADO_DISPATCH_POLL_SECS", "0.25")
MIN_ROWS = 10
RECENT_LINES = 400
try:
    sys.exit(main())
except Refused as exc:
    print(f"dispatch-agy-audit: refused: {str(exc).replace(chr(10), ' ')}", file=sys.stderr)
    sys.exit(2)
PY
