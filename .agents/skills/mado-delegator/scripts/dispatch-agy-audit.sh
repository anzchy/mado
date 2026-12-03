#!/bin/bash
# dispatch-agy-audit.sh <round> --worktree <wt> --branch <b> --head <sha> --base <sha> --agy-pane <wN:pX>
#   [--agy-dir <dir>] [--record-dir <dir>]
# dispatch-agy-audit.sh <round> --check --head <sha> [--record-dir <dir>]
# #1005 stage 2 of the three-stage audit: send agy-auditor both stage-1 reports of a round (dispatch-audit.sh, stage 1)
# and have it write the one final report. Stage 3 is `--check` (below).
# Refused (exit 2, `dispatch-agy-audit: refused: <reason>`) before any write or state-changing herdr call:
#   arguments; worktree-preconditions.sh (branch, head); a base that is not a commit or not an ancestor of the head;
#   the stage-1 record <record-dir>/<round>-dispatch.json missing, unreadable, for another task or head, or not done;
#   for gpt-auditor and opus-auditor: no entry, no report path, no report file, a report older than its dispatched_at
#   (same second counts as fresh), not exactly one `Report-Task: <round>` line, not exactly one valid COUNT line, no
#   VERDICT line, or the head's 7-character prefix absent; an agy dir that is not an absolute, existing, writable
#   directory or that lies under /tmp; an attempt of this head still running (.started without .exit); two attempts
#   already made for this head (ask the owner); a .started without .exit at the new attempt's path (orphaned run); the
#   new attempt's report already present; `herdr agent list` failing; any agent on the agy-auditor pane (busy).
# Then attempt n (1 + attempts recorded for this head; a record for another head is replaced) writes, in the agy dir,
# <round>-agy<n>-{diff.patch,request.md,settings.json,prompt.txt}; finished files of an older run with the same names
# are moved aside (<file>.<head7>.prev), never deleted. The pane is renamed agy-auditor and runs agy-audit-run.sh.
# Acknowledged = <report>.started appears within MADO_DISPATCH_START_SECS, with exactly the line
# `Report-Task: <round>-agy<n>` and an mtime not before this attempt's dispatched_at.
# Exit 0 prints `dispatched <round> @ <head>: agy-auditor acknowledged (attempt n of 2)`, `report: agy-auditor <path>`
# and `report-task: <round>-agy<n>`; exit 1 prints `NOT DONE <round>: agy-auditor not acknowledged (<reason>)`.
# Every attempt is kept in <record-dir>/<round>-final-dispatch.json. Stage-1 verdicts and COUNT lines are never printed.
# --check (#1005 WI-4, read-only, no herdr): judges only the latest attempt recorded for --head and its report, never a
# stage-1 record or report, and never the attempt's ack flag. Valid = the report exists, its mtime is not before the
# attempt's dispatched_at (same second counts), exactly one `Report-Task: <round>-agy<n>` line, exactly one VERDICT line
# and it names head7, exactly one valid COUNT line, exactly one STAGE1 line `STAGE1 gpt=<basename> opus=<basename>` of
# the stored stage-1 reports. Exit 0: `final <round> @ <head7>: <COUNT line>` and `verdict: <VERDICT line>` (plus
# `note: agy-auditor exited <n> (log <path>)` when the run's .exit is non-zero). Exit 1 on stderr:
# `NOT DONE <round>: agy-auditor report <reason>; retry once with dispatch-agy-audit.sh` after attempt 1, `...; stop and
# ask the owner` after attempt 2 (a non-zero .exit names `exit <n>` and the log), or `NOT DONE <round>: agy-auditor
# report not ready (attempt <n> still running); wait for the listener`. Exit 2: usage, or no attempt for that head
# (`refused: no agy-auditor dispatch for <round> at <head>`).
# python3 -B writes no bytecode cache (Xcode's python3 would write one under $HOME/Library/Caches), so --check writes nothing.
MADO_DISPATCH_DIR=$(cd "$(dirname "$0")" && pwd -P) exec python3 -B - "$@" <<'PY'
import calendar
import json
import os
import re
import shlex
import subprocess
import sys
import time

HERE = os.environ["MADO_DISPATCH_DIR"]
SKILL = os.path.dirname(HERE)
RUNNER = os.path.join(HERE, "agy-audit-run.sh")
REQUEST_TEMPLATE = os.path.join(SKILL, "references", "templates", "agy-synthesis-request.md")
SETTINGS_TEMPLATE = os.path.join(SKILL, "references", "agy-auditor-permissions.json")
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
    if not any(re.match(r"VERDICT\b", line) for line in lines):
        raise Refused(f"{name} report {report} has no VERDICT line")
    if not any(head[:7] in line for line in lines):
        raise Refused(f"{name} report {report} does not name the head {head[:7]}")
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
    stem = os.path.join(directory, f"{rnd}-agy{n}")
    report = f"{stem}.md"
    return {"report": report, "started": f"{report}.started", "exit": f"{report}.exit", "log": f"{report}.log",
            "diff": f"{stem}-diff.patch", "request": f"{stem}-request.md", "settings": f"{stem}-settings.json",
            "prompt": f"{stem}-prompt.txt"}


def busy_check(pane):
    try:
        result = subprocess.run(["herdr", "agent", "list"], text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Refused(f"herdr agent list unavailable ({type(exc).__name__}); cannot tell whether {pane} is busy") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:120]
        raise Refused(f"herdr agent list failed ({detail or result.returncode}); cannot tell whether {pane} is busy")
    try:
        agents = json.loads(result.stdout)["result"]["agents"]
        on_pane = [a for a in agents if isinstance(a, dict) and a.get("pane_id") == pane]
    except (KeyError, TypeError, ValueError) as exc:
        raise Refused(f"herdr agent list output is not readable; cannot tell whether {pane} is busy") from exc
    if on_pane:
        agent = on_pane[0]
        raise Refused(f"pane {pane} is busy: agent {agent.get('agent')} ({agent.get('name')}) runs there; "
                      "it does not count as an attempt")


def herdr(*args):
    try:
        result = subprocess.run(["herdr", *args], text=True, capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise NotAcked(f"herdr {args[0]} {args[1]} unavailable: {type(exc).__name__}") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:120]
        raise NotAcked(f"herdr {args[0]} {args[1]} failed: {detail or result.returncode}")


def fill(template, values, what):
    def one(match):
        if match.group(1) not in values:
            raise Refused(f"{what} has an unknown placeholder {match.group(0)}")
        return values[match.group(1)]
    return re.sub(r"\{\{([A-Z_]+)\}\}", one, template)


def settings_for(values, same_request):
    with open(SETTINGS_TEMPLATE, encoding="utf-8") as handle:
        template = json.load(handle)
    settings = {k: v for k, v in template.items() if k != "$comment"}
    permissions = {}
    for key, entries in template.get("permissions", {}).items():
        kept = [e for e in entries if not (same_request and e == "read_file({{OPUS_AUDIT_REQUEST}})")]
        permissions[key] = [fill(e, values, "the permission template") for e in kept]
    settings["permissions"] = permissions
    return json.dumps(settings, indent=2) + "\n"


def diff_text(wt, base, head):
    parts = []
    for args in (["log", "--no-color", "--stat", "--no-ext-diff", "--no-textconv", f"{base}..{head}"],
                 ["diff", "--no-color", "--no-ext-diff", "--no-textconv", base, head]):
        result = git(wt, "-c", "diff.external=", *args)
        if result.returncode != 0:
            raise Refused(f"git {args[0]} {base}..{head} failed in {wt}: {result.stderr.strip()[:120]}")
        parts.append(result.stdout)
    return "".join(parts)


def acked(started, task, since, deadline):
    while True:
        try:
            if int(os.stat(started).st_mtime) >= since:
                with open(started, encoding="utf-8", errors="replace") as handle:
                    lines = handle.read().splitlines()
                if lines.count(f"Report-Task: {task}") == 1:
                    return True
        except OSError:
            pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(POLL)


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
    verdicts = [line for line in lines if re.match(r"VERDICT\b", line)]
    if len(verdicts) != 1:
        return f"{report} has {len(verdicts)} VERDICT lines, not exactly one"
    if head[:7] not in verdicts[0]:
        return f"{report} VERDICT line does not name the head {head[:7]}"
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
    status = None
    try:
        with open(f"{report}.exit", encoding="utf-8") as handle:
            status = int(handle.read().strip())
    except (OSError, ValueError):
        status = None
    problem = report_problem(latest, rnd, head)
    if problem is None:
        with open(report, encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
        count = next(line for line in lines if re.match(r"COUNT\b", line)).rstrip()
        verdict = next(line for line in lines if re.match(r"VERDICT\b", line)).rstrip()
        print(f"final {rnd} @ {head[:7]}: {count}")
        print(f"verdict: {verdict}")
        if status not in (None, 0):
            print(f"note: agy-auditor exited {status} (log {report}.log)")
        return 0
    if os.path.lexists(f"{report}.started") and not os.path.lexists(f"{report}.exit"):
        print(f"NOT DONE {rnd}: agy-auditor report not ready (attempt {n} still running); wait for the listener", file=sys.stderr)
        return 1
    if status not in (None, 0):
        problem += f"; the run ended with exit {status} (log {report}.log)"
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
    for prior in attempts:
        report = prior.get("report") or ""
        if os.path.lexists(f"{report}.started") and not os.path.lexists(f"{report}.exit"):
            raise Refused(f"attempt {prior.get('report_task')} at {head} is still running ({report}.started has no .exit); "
                          f"wait for it to end; if no agy-audit-run.sh process is left, move {report}.started aside "
                          "and dispatch again")
    if len(attempts) >= MAX_ATTEMPTS:
        raise Refused(f"{MAX_ATTEMPTS} agy-auditor attempts already made for {rnd} at {head}; stop and ask the owner")
    n = len(attempts) + 1
    task = f"{rnd}-agy{n}"
    paths = names(directory, rnd, n)
    started, exited = os.path.lexists(paths["started"]), os.path.lexists(paths["exit"])
    if started and not exited:
        raise Refused(f"{paths['started']} exists without {os.path.basename(paths['exit'])}: a run is still running or "
                      "orphaned at this attempt's path; check the agy-auditor pane, then move it aside")
    if os.path.lexists(paths["report"]) and not (started and exited):
        raise Refused(f"agy-auditor report {paths['report']} already exists; a new attempt writes a new report")
    leftovers = [p for p in paths.values() if os.path.lexists(p)]
    busy_check(pane)

    # Everything below is computed before the first write, so a template error writes nothing.
    values = {"ROUND": rnd, "HEAD": head, "BASE": base, "WORKTREE": wt, "AUDIT_REQUEST": requests["gpt"],
              "OPUS_AUDIT_REQUEST": requests["opus"], "GPT_REPORT": stage1_reports["gpt"], "OPUS_REPORT": stage1_reports["opus"],
              "DIFF": paths["diff"], "REPORT": paths["report"], "REPORT_TASK": task, "REQUEST": paths["request"]}
    with open(REQUEST_TEMPLATE, encoding="utf-8") as handle:
        request_text = fill(handle.read(), values, "the synthesis template")
    settings_text = settings_for(values, requests["gpt"] == requests["opus"])
    patch = diff_text(wt, base, head)
    prompt = (f"Final audit round {rnd} at head {head}: read and follow {paths['request']} with the file read tool "
              f"(no shell commands). Write your report only to {paths['report']}, with exactly one line "
              f"`Report-Task: {task}`.\nReport-Task: {task}")

    if leftovers:
        tag = next((str(a.get("head", ""))[:7] for a in old_attempts if a.get("report_task") == task and a.get("head") != head), "") or "old"
        move_aside(leftovers, tag)
    write(paths["diff"], patch)
    write(paths["request"], request_text)
    write(paths["settings"], settings_text)
    write(paths["prompt"], prompt)

    since = int(time.time())
    entry = {"head": head, "report": paths["report"], "report_task": task,
             "stage1": {"gpt": stage1_reports["gpt"], "opus": stage1_reports["opus"]},
             "request": paths["request"], "settings": paths["settings"], "diff": paths["diff"], "prompt": paths["prompt"],
             "pane": pane, "dispatched_at": iso(since), "acked": False}
    command = "bash " + " ".join(shlex.quote(p) for p in (RUNNER, paths["settings"], paths["prompt"], wt, paths["report"]))
    try:
        herdr("pane", "rename", pane, "agy-auditor")
        herdr("pane", "run", pane, command)
        if not acked(paths["started"], task, since, time.monotonic() + START):
            raise NotAcked(f"{paths['started']} did not appear with `Report-Task: {task}` within {START:g}s")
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
POLL = timer("MADO_DISPATCH_POLL_SECS", "0.25")
try:
    sys.exit(main())
except Refused as exc:
    print(f"dispatch-agy-audit: refused: {str(exc).replace(chr(10), ' ')}", file=sys.stderr)
    sys.exit(2)
PY
