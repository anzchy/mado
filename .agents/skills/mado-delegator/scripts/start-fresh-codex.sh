#!/bin/bash
# Start a fresh Codex pane and confirm that its first task actually starts (#804).
# #930: the helper's own directory, for worktree-preconditions.sh beside it.
MADO_FRESH_CODEX_DIR=$(cd "$(dirname "$0")" && pwd -P) exec python3 - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys
import time


class Refused(Exception):
    pass


def timer(name, default):
    raw = os.environ.get(name, default)
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", raw):
        raise Refused(f"invalid {name}")
    value = float(raw)
    if not 0 < value <= 300:
        raise Refused(f"invalid {name}")
    return value


def herdr(*args):
    try:
        result = subprocess.run(["herdr", *args], text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired, UnicodeDecodeError) as exc:
        raise Refused(f"herdr {' '.join(args[:2])} unavailable: {type(exc).__name__}") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:120]
        raise Refused(f"herdr {' '.join(args[:2])} failed: {detail or result.returncode}")
    return result.stdout


def agent_for(pane, name=None):
    try:
        envelope = json.loads(herdr("agent", "list"))
        if envelope["result"]["type"] != "agent_list":
            raise ValueError("wrong response type")
        agents = envelope["result"]["agents"]
        matches = [agent for agent in agents if agent.get("pane_id") == pane]
        if len(matches) != 1 or matches[0].get("agent") != "codex":
            raise ValueError("expected one Codex agent for pane")
        if name is not None and sum(agent.get("name") == name for agent in agents) > 1:
            raise Refused(f"duplicate or ambiguous agent name {name}")
        return matches[0]
    except (KeyError, TypeError, ValueError) as exc:
        raise Refused(f"agent list has no unambiguous Codex entry for {pane}") from exc


def check_implementer_process(pane, name):
    if not re.fullmatch(r"gpt-imple-[a-z0-9-]+", name):
        return
    restart = (f"/quit in the pane, then herdr agent start {name} --kind codex --pane {pane} "
               "-- -m gpt-6-sol -c model_reasoning_effort=medium -s danger-full-access")
    try:
        envelope = json.loads(herdr("pane", "process-info", "--pane", pane))
        if envelope["result"]["type"] != "pane_process_info":
            raise ValueError("wrong response type")
        info = envelope["result"]["process_info"]
        if info["pane_id"] != pane or not isinstance(info["foreground_processes"], list):
            raise ValueError("wrong pane or process list")
        processes = info["foreground_processes"]
        codex = [item for item in processes if isinstance(item, dict) and
                 isinstance(item.get("argv"), list) and item["argv"] and
                 all(isinstance(arg, str) for arg in item["argv"]) and
                 os.path.basename(item["argv"][0]) == "codex"]
    except (Refused, KeyError, TypeError, ValueError) as exc:
        raise Refused(f"pane {pane} Codex process unreadable: {exc}; {restart}") from exc
    if len(codex) != 1:
        raise Refused(f"pane {pane} Codex process not found or ambiguous; {restart}")
    argv = codex[0]["argv"]
    value_options = {"-m", "-c", "-p", "-C", "--model", "--config", "--profile", "--cd"}
    sandbox = None
    i = 1
    while i < len(argv):
        arg = argv[i]
        if arg == "--":
            break
        if arg in value_options:
            if i + 1 < len(argv) and argv[i + 1] == "--":
                break
            i += 2
            continue
        if arg in ("-s", "--sandbox"):
            if i + 1 < len(argv) and argv[i + 1] == "--":
                break
            sandbox = argv[i + 1] if i + 1 < len(argv) else ""
            i += 2
            continue
        if arg.startswith("--sandbox="):
            sandbox = arg[len("--sandbox="):]
        elif arg.startswith("-s"):
            sandbox = arg[2:].removeprefix("=")
        i += 1
    if sandbox != "danger-full-access":
        raise Refused(f"pane {pane} missing -s danger-full-access; {restart}")


ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def normalized_cwd(value):
    if not isinstance(value, str) or not value.strip():
        raise Refused("missing pane cwd")
    path = os.path.expanduser(value.strip())
    if not os.path.isabs(path):
        raise Refused("pane cwd is not absolute")
    return os.path.realpath(path)


def check_cwd(value, source="pane"):
    actual = normalized_cwd(value)
    expected = EXPECTED_SCREEN_CWD if source == "screen" else EXPECTED_CWD
    if actual != expected:
        raise Refused(f"{source} cwd {actual} != expected {expected}")


def pane_screen(pane):
    return ANSI.sub("", herdr("pane", "read", pane, "--source", "recent-unwrapped", "--lines", "2000"))


HINTS = {"? for shortcuts", "? for help", "? for commands", "← for agents · ? for shortcuts"}


def is_hint(line):
    return line in HINTS or bool(re.fullmatch(r"(?:← for agents · )?\? for (?:shortcuts|help|commands)\s+⚠\s+\d+ warnings?(?:\s+·\s+f\d+ to view)?", line))


# #1046: a narrow pane wraps the footer's path over more rows (2026-12-07: `… · ~/Documents/mac-app/picsee-wt/gpt-`, then
# `auditor`). A continuation row is one path piece (no space, no ›, no ·) at the footer row's indent; the pieces join
# back into the path, which check_cwd then compares with the expected cwd, so another tail refuses.
FOOTER_PIECE = re.compile(r"[^\s›·]+")
FOOTER_ROWS = 4


def footer_block(lines, footer):
    """The footer row's cwd joined with the rows its path wrapped onto, and the index of the first row after them."""
    cwd = lines[footer].rsplit("·", 1)[-1].strip()
    indent = len(lines[footer]) - len(lines[footer].lstrip())
    i = footer + 1
    while i < len(lines) and i <= footer + FOOTER_ROWS and FOOTER_PIECE.fullmatch(lines[i].strip()) and \
            len(lines[i]) - len(lines[i].lstrip()) == indent:
        cwd += lines[i].strip()
        i += 1
    return cwd, i


def row(line):
    return repr(line[:60])


def screen_verdict(screen):
    """(state, why): why names the row or shape that kept the screen from reading as an empty fresh prompt."""
    title = screen.rfind(">_ OpenAI Codex (v")
    dialog = screen.rfind("Where should the new conversation run?")
    if dialog > title:
        if "1. Use current Git worktree" not in screen[dialog:]:
            raise Refused("directory dialog has no current-worktree option 1")
        return "dialog", "the directory dialog is open"
    new_echo = screen.rfind("/new")
    if title < 0 or title <= new_echo:
        return "waiting", "no Codex title row '>_ OpenAI Codex (v…' after the last /new"
    lines = screen[title:].splitlines()
    if len(lines) < 4:
        return "waiting", "fewer than 4 rows under the Codex title"
    cwd = lines[1].strip()
    footer = next((i for i in range(len(lines) - 1, 1, -1) if "Context 0% used" in lines[i]), -1)
    if footer < 0:
        return "waiting", "no 'Context 0% used' footer row under the Codex title"
    placeholder = "› Ask Codex to do anything"
    body = [line.strip() for line in lines[2:footer] if line.strip()]
    header = re.compile(r"(?:permissions: .+|model: .+)")
    def logo(line):
        return bool(line) and all(ch.isspace() or "\u2500" <= ch <= "\u259f" or "\u2800" <= ch <= "\u28ff" for ch in line)
    if body.count(placeholder) != 1:
        return "waiting", f"{body.count(placeholder)} placeholder rows {placeholder!r} above the footer, expected 1"
    index = body.index(placeholder)
    before = body[:index]
    if sum(line.startswith("Tip:") for line in before) > 1:
        return "submitted", "more than one Tip row above the composer"
    other = next((line for line in before if not is_hint(line) and not line.startswith("Tip:") and not header.fullmatch(line) and not logo(line)), None)
    if other is not None:
        return "submitted", f"row {row(other)} above the composer is not a header, hint, tip or logo row"
    other = next((line for line in body[index + 1:] if not is_hint(line)), None)
    if other is not None:
        return "submitted", f"row {row(other)} between the composer and the footer is not a hint"
    footer_cwd, after = footer_block(lines, footer)
    other = next((line.strip() for line in lines[after:] if line.strip() and not is_hint(line.strip())), None)
    if other is not None:
        return "submitted", f"row {row(other)} under the footer is neither its wrapped path nor a hint"
    check_cwd(cwd, "screen")
    check_cwd(footer_cwd, "screen")
    # i1046-fix1 (audit M2): a why even here, for a caller that refuses an empty screen (start: unchanged since /new).
    return "empty", "empty Codex prompt"


def screen_state(screen):
    return screen_verdict(screen)[0]


# #1031: the dialog sometimes drops the first Enter. Retry Enter only (never 1 again: once the dialog has closed, 1 would
# be typed into the composer), only while the dialog is still the latest screen, and at most DIALOG_ENTERS in total.
DIALOG_ENTERS = 3


def dialog_closed(pane, text):
    return Refused(f"directory dialog closed but the Codex prompt is not empty (composer {shown(text)}); "
                   f"clear it in {pane} (ctrl+u), then rerun")


def answer_dialog(pane, deadline, previous):
    """Choose option 1 (Use current Git worktree) and confirm the dialog closed to an empty fresh Codex prompt."""
    # i1031-fix1 (audit H2, M5): dialog text above a composer that holds anything (a draft, /new residue, or text that
    # cannot be read) is scrollback of a dialog that already closed: no key at all, not even 1.
    below = live_composer(previous)
    if below:
        raise dialog_closed(pane, below)
    herdr("pane", "send-keys", pane, "1")
    herdr("pane", "send-keys", pane, "enter")
    enters, entered_at = 1, time.monotonic()
    retry_after = max(POLL * 2, min(1.0, START / 4))
    state, screen, after = "dialog", previous, None
    while time.monotonic() < deadline:
        screen = pane_screen(pane)
        state = screen_state(screen)
        if state == "empty" and screen != previous:
            return
        # fix1 (reviewer M1) and i1031-fix1 (audit H2): a dialog that closed back to this session without a new title
        # is still the newest marker. Any text in a composer below it, /new residue included, or a composer that
        # cannot be read, means it closed: no retry Enter may reach that composer.
        after = live_composer(screen) if state == "dialog" else None
        if after:
            break
        if state == "dialog" and enters < DIALOG_ENTERS and time.monotonic() - entered_at >= retry_after:
            herdr("pane", "send-keys", pane, "enter")
            enters, entered_at = enters + 1, time.monotonic()
        time.sleep(POLL)
    if state == "dialog" and not after:
        raise Refused(f"directory dialog still open after {enters} Enter presses on option 1 (Use current Git worktree); "
                      f"answer it by hand in {pane}, then rerun prompt-and-confirm")
    text = after or live_composer(screen)
    if text:
        raise dialog_closed(pane, text)
    raise Refused(f"directory dialog did not close to an empty Codex prompt ({screen_verdict(screen)[1]}); "
                  f"check {pane} by hand, then rerun prompt-and-confirm")


PLACEHOLDER = "Ask Codex to do anything"
# #1031: what a failed run leaves behind: a slash, then /new typed once or more, with or without its slash, maybe cut
# short (/new, /newnew as seen 2026-12-07, /new/new, /ne). Nothing else: /newer or x/new is a draft.
RESIDUE = re.compile(r"/(?:/?new)*(?:/?ne?|/)?")


# i1031-fix1 (audit H1): a Codex footer with no readable composer above it is treated as a draft, never as empty.
UNREADABLE = "\0unreadable"
COMPOSER_LINES = 20


def composer_text(screen):
    """The composer above the last status footer: its › line plus the wrapped lines under it, joined with spaces.
    '' for the placeholder; None only when no Codex footer is on screen; UNREADABLE when a footer is there but no
    › line is reached through non-blank lines (a blank line inside a multi-line draft, or no › line at all)."""
    lines = screen.splitlines()
    footer = next((i for i in range(len(lines) - 1, -1, -1) if re.search(r"Context \d+% used", lines[i])), -1)
    if footer < 0:
        return None
    i = footer - 1
    while i >= 0 and not lines[i].strip():
        i -= 1
    parts = []
    while i >= 0 and len(parts) < COMPOSER_LINES:
        line = lines[i].strip()
        if not line:
            return UNREADABLE
        if line.startswith("›"):
            parts.append(line[1:].strip())
            text = " ".join(reversed(parts)).strip()
            return "" if text == PLACEHOLDER else text
        parts.append(line)
        i -= 1
    return UNREADABLE


def live_composer(screen):
    """The composer that keys would reach: below the newest directory dialog marker when it is newer than the title."""
    title = screen.rfind(">_ OpenAI Codex (v")
    dialog = screen.rfind("Where should the new conversation run?")
    return composer_text(screen[dialog:] if dialog > title else screen)


def shown(text):
    return "unreadable: a wrapped or multi-line draft?" if text == UNREADABLE else repr(text[:60])


def is_residue(text):
    return bool(text) and len(text) <= 40 and RESIDUE.fullmatch(text) is not None


def wait_composer_empty(pane):
    deadline = time.monotonic() + max(POLL * 4, min(2.0, START / 4))
    while True:
        if live_composer(pane_screen(pane)) == "":
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(POLL)


def clear_residue(pane, text):
    """Clear /new residue: ctrl+u, then one backspace per character; confirm the composer is empty after each."""
    herdr("pane", "send-keys", pane, "ctrl+u")
    if wait_composer_empty(pane):
        return
    herdr("pane", "send-keys", pane, *(["backspace"] * len(text)))
    if wait_composer_empty(pane):
        return
    raise Refused(f"Codex composer in {pane} still holds {text!r} after ctrl+u and backspace; "
                  "clear it by hand (focus the pane, ctrl+u), then rerun")


def check_composer(pane, screen):
    """#1031: clear /new residue, refuse any other unsent text (a real draft) before a key is sent."""
    text = live_composer(screen)
    if not text:
        return False
    if text == UNREADABLE:
        raise Refused(f"Codex composer in {pane} cannot be read (a wrapped or multi-line draft?); it was left alone: "
                      "send or clear it in the pane (ctrl+u), then rerun")
    if not is_residue(text):
        raise Refused(f"Codex composer in {pane} holds unsent text {text[:60]!r}; it is not /new residue, so it was "
                      "left alone: send or clear it in the pane (ctrl+u), then rerun")
    clear_residue(pane, text)
    return True


def restore_name(pane, name):
    herdr("agent", "rename", pane, name)
    herdr("pane", "rename", pane, name)
    entry = agent_for(pane, name)
    if entry.get("name") != name:
        raise Refused(f"agent name was not restored for {pane}")
    check_cwd(entry.get("cwd"))
    return entry


def start(pane, name):
    prior = agent_for(pane)
    if prior.get("agent_status") not in ("idle", "done"):
        raise Refused(f"agent is {prior.get('agent_status')}, not idle")
    check_cwd(prior.get("cwd"))
    before = pane_screen(pane)
    if check_composer(pane, before):
        before = pane_screen(pane)
    if screen_state(before) == "empty":
        return True
    herdr("pane", "send-text", pane, "/new")
    deadline = time.monotonic() + START
    enters = 0
    entered_at = None
    screen = before  # i1046-fix1 (audit L3): a deadline that passes before the first poll still names the screen
    try:
        while time.monotonic() < deadline:
            screen = pane_screen(pane)
            state = screen_state(screen)
            if state == "dialog":
                answer_dialog(pane, deadline, screen)
                break
            if state == "empty" and screen != before:
                break
            if composer_text(screen) == "/new":
                if enters == 0 or (enters == 1 and "start a new chat during a conversation" in screen and entered_at is not None and time.monotonic() - entered_at >= min(0.5, START / 3)):
                    herdr("pane", "send-keys", pane, "enter")
                    enters += 1
                    entered_at = time.monotonic()
            time.sleep(POLL)
        else:
            # #1193: a fresh empty prompt is reused before /new. If an older session ignores /new,
            # report the unchanged screen alongside the parser's reason.
            state, why = screen_verdict(screen)
            if screen == before:
                why = f"{why}, screen unchanged since before /new"
            raise Refused(f"fresh directory dialog or empty Codex prompt never appeared ({why}); "
                          f"check {pane} by hand, then rerun prompt-and-confirm")
    except Refused as exc:
        # A failed dispatch must not leave /new in the editable composer; a failed clear joins the reason.
        text = live_composer(pane_screen(pane))
        if is_residue(text):
            try:
                clear_residue(pane, text)
            except Refused as cleanup:
                raise Refused(f"{exc}; {cleanup}") from exc
        raise
    restore_name(pane, name)
    wait_startup_idle(pane, name)
    return False


def wait_startup_idle(pane, name):
    """Codex may report working while a new session starts its MCP servers."""
    deadline = time.monotonic() + STARTUP_WAIT
    while True:
        entry = agent_for(pane, name)
        check_cwd(entry.get("cwd"))
        screen = pane_screen(pane)
        state, why = screen_verdict(screen)
        if state == "submitted":
            raise Refused(f"pane {pane} has conversation content during startup wait ({why})")
        if state == "empty" and entry.get("agent_status") in ("idle", "done"):
            return
        if time.monotonic() >= deadline:
            raise Refused(f"agent is {entry.get('agent_status')} after {STARTUP_WAIT:g}s startup wait; "
                          f"fresh empty Codex prompt not idle ({why}); check {pane} by hand")
        time.sleep(POLL)


def wait_working(pane, name):
    deadline = time.monotonic() + CONFIRM
    while time.monotonic() < deadline:
        entry = agent_for(pane, name)
        if entry.get("name") != name:
            raise Refused("agent name was lost after prompting")
        check_cwd(entry.get("cwd"))
        if entry.get("agent_status") == "working":
            return True
        time.sleep(POLL)
    return False


def prompt_and_confirm(pane, name, prompt):
    if not prompt.strip():
        raise Refused("empty task prompt")
    check_cwd(agent_for(pane).get("cwd"))
    entry = restore_name(pane, name)
    if entry.get("agent_status") not in ("idle", "done"):
        raise Refused(f"agent is {entry.get('agent_status')}, not idle")
    screen = pane_screen(pane)
    state = screen_state(screen)
    # i1031-fix1 (audit M5): the composer check runs before any dialog is answered; on an active dialog it reads the
    # composer below the dialog marker (none: nothing to check).
    if check_composer(pane, screen):
        screen = pane_screen(pane)
        state = screen_state(screen)
    if state == "dialog":
        answer_dialog(pane, time.monotonic() + START, screen)
        restore_name(pane, name)
    elif state != "empty":
        raise Refused(f"fresh Codex prompt is not empty ({screen_verdict(screen)[1]})")
    for attempt in (1, 2):
        PROMPTS_SENT.append(attempt)  # #1046: counted before the call; a failed run reports it (no fallback re-prompt)
        herdr("agent", "prompt", name, prompt)
        if wait_working(pane, name):
            return
        if attempt == 2:
            break
        screen = pane_screen(pane)
        state = screen_state(screen)
        if state == "dialog":
            answer_dialog(pane, time.monotonic() + START, screen)
            restore_name(pane, name)
        elif state != "empty":
            raise Refused("prompt was submitted but agent did not reach working")
    raise Refused("agent never reached working after two prompt attempts")


PROMPTS_SENT = []


def check_fresh(pane):
    """#1046: read-only. Exit 0 only for an idle agent whose live composer is empty in a fresh session (the same parser
    as the start path: Codex title, Context 0% footer with its wrapped path, no prior prompt, no dialog). No key."""
    entry = agent_for(pane)
    if entry.get("agent_status") not in ("idle", "done"):
        raise Refused(f"agent is {entry.get('agent_status')}, not idle")
    check_cwd(entry.get("cwd"))
    screen = pane_screen(pane)
    text = live_composer(screen)
    if text:
        raise Refused(f"Codex composer in {pane} holds {shown(text)}; not an empty composer")
    state, why = screen_verdict(screen)
    if state != "empty":
        raise Refused(f"pane {pane} is not a fresh empty Codex prompt ({why})")


TASK_NAME = re.compile(r"[1-9][0-9]*-[A-Za-z0-9][A-Za-z0-9._-]*")


def check_task_worktree(name, cwd, task_worktree, prompt):
    """#901: one task, one worktree. Runs before the pane is touched."""
    if task_worktree is None:
        if "-imple-" in name and not TASK_NAME.fullmatch(os.path.basename(cwd)):
            raise Refused(f"--cwd {cwd} is a pane home and {name} is an implementer; pass --task-worktree <picsee-wt/<issue>-<slug>> for a new task (new-task-worktree.sh prints the line)")
        return
    path = os.path.expanduser(task_worktree)
    if not os.path.isabs(path):
        raise Refused("task worktree is not absolute")
    if not os.path.isdir(path):
        raise Refused(f"task worktree {path} is not a directory (does not exist?)")
    path = os.path.realpath(path)
    if path == cwd:
        raise Refused(f"task worktree {path} is the pane home --cwd; a task needs its own worktree")
    try:
        top = subprocess.run(["git", "-C", path, "rev-parse", "--show-toplevel"], text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Refused(f"git unavailable for the task worktree: {type(exc).__name__}") from exc
    if top.returncode != 0 or os.path.realpath(top.stdout.strip()) != path:
        raise Refused(f"task worktree {path} is not a worktree root")
    if not TASK_NAME.fullmatch(os.path.basename(path)):
        raise Refused(f"task worktree {path} is not a task worktree (expected picsee-wt/<issue>-<slug>)")
    # #901 fix1: picsee-wt/<issue>-<slug> beside the pane home, in the pane home's repository.
    root = os.path.dirname(cwd)
    if os.path.dirname(path) != root:
        raise Refused(f"task worktree {path} is not under the picsee-wt root {root} of the pane home")
    if git_common_dir(path) != git_common_dir(cwd):
        raise Refused(f"task worktree {path} is not a worktree of the pane home's repository ({cwd})")
    check_preconditions(path)
    home = os.path.expanduser("~")
    named = {path, os.path.expanduser(task_worktree)}
    named |= {"~" + p[len(home):] for p in list(named) if p.startswith(home + os.sep)}
    if prompt is not None and not any(names_path(live_prompt(prompt), p) for p in named):
        raise Refused(f"prompt does not name the task worktree {path} as a whole path in live text (not in a comment); the session starts in the pane home and works only there")


def check_preconditions(path):
    """#930: no rebase, merge, cherry-pick or revert in progress, and on the branch the task identity records."""
    args = [os.path.join(os.environ.get("MADO_FRESH_CODEX_DIR", ""), "worktree-preconditions.sh"), path]
    # fix1 (opus L4): fail closed. mark-target.mjs always records the branch, so a task worktree without it is refused.
    identity = os.path.join(path, ".build/mado-verify/task-identity.json")
    if not os.path.lexists(identity):
        raise Refused(f"task identity {identity} is missing; the branch cannot be checked (write it with new-task-worktree.sh or mark-target.mjs)")
    try:
        with open(identity, encoding="utf-8") as handle:
            branch = json.load(handle).get("branch")
    except (OSError, ValueError, AttributeError) as exc:
        raise Refused(f"task identity {identity} is unreadable: {type(exc).__name__}") from exc
    if not isinstance(branch, str) or not branch:
        raise Refused(f"task identity {identity} has no valid branch")
    args += ["--branch", branch]
    try:
        result = subprocess.run(["bash", *args], text=True, capture_output=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Refused(f"worktree preconditions unavailable: {type(exc).__name__}") from exc
    if result.returncode != 0:
        reason = (result.stderr.strip().splitlines() or [f"exit {result.returncode}"])[-1]
        raise Refused(reason.removeprefix("preconditions: refused: "))


def git_common_dir(at):
    try:
        out = subprocess.run(["git", "-C", at, "rev-parse", "--path-format=absolute", "--git-common-dir"], text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Refused(f"git unavailable for {at}: {type(exc).__name__}") from exc
    if out.returncode != 0:
        raise Refused(f"{at} is not a git worktree")
    return os.path.realpath(out.stdout.strip())


def live_prompt(prompt):
    # HTML comments and `#` comment lines are not instructions; `#<digits>` (an issue reference) starts no comment.
    text = re.sub(r"<!--.*?(?:-->|$)", " ", prompt, flags=re.S)
    return "\n".join(line for line in text.split("\n") if not re.match(r"\s*#(?![0-9])", line))


def names_path(text, path):
    # The path as a whole token: not a prefix of a longer path (…-old, …/sub) and not the tail of another word.
    return re.search(r"(?:^|(?<=[\s'\"`(\[<:=]))" + re.escape(path) + r"(?=$|[\s'\"`)\]>,;:]|\.(?:\s|$))", text) is not None


try:
    START = timer("MADO_FRESH_START_SECS", "45")
    STARTUP_WAIT = timer("MADO_FRESH_STARTUP_WAIT_SECS", "60")
    CONFIRM = timer("MADO_FRESH_CONFIRM_SECS", "20")
    POLL = timer("MADO_FRESH_POLL_SECS", "0.25")
    args = sys.argv[1:]
    # #901: --task-worktree <path> (after <pane> <agent-name>) names the task worktree a Codex implementer works in
    # while the pane stays in its pane home, which --cwd names. The other options keep their positions.
    task_worktree = None
    if "--task-worktree" in args:
        at = args.index("--task-worktree")
        if args.count("--task-worktree") != 1 or at < (3 if args[:1] == ["prompt-and-confirm"] else 2) or at + 1 >= len(args):
            raise Refused("invalid --task-worktree arguments")
        task_worktree = args[at + 1]
        del args[at:at + 2]
    check_only = bool(args) and args[0] == "check-fresh"
    if check_only:
        # #1046: check-fresh <pane> <agent-name> --cwd <worktree> [--screen-cwd <path>]
        if len(args) == 5 and args[3] == "--cwd":
            _, pane, name, _, expected = args
            screen_expected = expected
        elif len(args) == 7 and args[3] == "--cwd" and args[5] == "--screen-cwd":
            _, pane, name, _, expected, _, screen_expected = args
        else:
            raise Refused("invalid check-fresh arguments")
        prompt, start_mode = None, False
    elif args and args[0] == "prompt-and-confirm":
        if len(args) == 6 and args[3] == "--cwd":
            _, pane, name, _, expected, prompt = args
            screen_expected = expected
        elif len(args) == 8 and args[3] == "--cwd" and args[5] == "--screen-cwd":
            _, pane, name, _, expected, _, screen_expected, prompt = args
        else:
            raise Refused("invalid prompt-and-confirm arguments")
        start_mode = False
    elif len(args) == 4 and args[2] == "--cwd":
        pane, name, _, expected = args
        screen_expected = expected
        prompt = None
        start_mode = True
    elif len(args) == 6 and args[2] == "--cwd" and args[4] == "--prompt":
        pane, name, _, expected, _, prompt = args
        screen_expected = expected
        start_mode = True
    elif len(args) in (6, 8) and args[2] == "--cwd" and args[4] == "--screen-cwd" and (len(args) == 6 or args[6] == "--prompt"):
        pane, name, _, expected, _, screen_expected = args[:6]
        prompt = args[7] if len(args) == 8 else None
        start_mode = True
    else:
        raise Refused("usage: start-fresh-codex.sh <pane> <agent-name> --cwd <worktree> [--screen-cwd <path>] [--task-worktree <path>] [--prompt <text>] | check-fresh <pane> <agent-name> --cwd <worktree> [--screen-cwd <path>] | prompt-and-confirm <pane> <agent-name> --cwd <worktree> [--screen-cwd <path>] [--task-worktree <path>] <text>")
    if not re.fullmatch(r"w[0-9]+:p[A-Za-z0-9]+", pane) or not re.fullmatch(r"[a-z][a-z0-9-]+", name):
        raise Refused("invalid pane or agent name")
    EXPECTED_CWD = normalized_cwd(expected)
    EXPECTED_SCREEN_CWD = normalized_cwd(screen_expected)
    check_task_worktree(name, EXPECTED_CWD, task_worktree, prompt)
    if prompt is not None and prompt.startswith("-"):
        raise Refused("task prompt starts with -; herdr agent prompt has no safe option-like text argument")
    check_implementer_process(pane, name)
    if check_only:
        check_fresh(pane)
        print(f"fresh empty Codex prompt in {pane}")
        sys.exit(0)
    if start_mode:
        reused_fresh = start(pane, name)
    if prompt is not None:
        prompt_and_confirm(pane, name, prompt)
        if start_mode and reused_fresh:
            print("start-fresh-codex: reused-fresh=1")
        print(f"fresh Codex {name} working in {pane}")
    else:
        print(f"fresh Codex {name} ready in {pane}; prompt-and-confirm required")
except Refused as exc:
    sent = f"; {len(PROMPTS_SENT)} prompt{'s' if len(PROMPTS_SENT) != 1 else ''} already sent" if PROMPTS_SENT else ""
    print(f"FAIL start-fresh-codex: {str(exc).replace(chr(10), ' ')}{sent}", file=sys.stderr)
    # i1046-fix1 (audit M1): structured evidence for dispatch-audit.sh (which sets MADO_FRESH_PROMPTS_MARKER=1; other
    # callers keep the one-line refusal), printed only by a handled refusal: the fallback runs only on prompts-sent=0.
    # A signal or an uncaught exception prints none, so it never counts as "no prompt sent".
    if os.environ.get("MADO_FRESH_PROMPTS_MARKER") == "1":
        print(f"start-fresh-codex: prompts-sent={len(PROMPTS_SENT)}")
    sys.exit(1)
PY
