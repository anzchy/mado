#!/bin/bash
# start-agy-auditor.sh <pane wN:pX> [--agy-dir <dir>]
# #1005 fix1: start the persistent agy-auditor pane. The pane must be at its shell prompt (no agent on it); its working
# directory is the pane's workspace (the agy-auditor home worktree). Writes <agy dir>/agy-auditor-settings.json, the
# session permission list references/agy-auditor-permissions.json filled with real paths, creates <agy dir>/rounds and
# <agy dir>/reports, and runs
#   herdr agent start agy-auditor --kind agy --pane <pane> --timeout 120000 -- \
#     --model ${MADO_AGY_MODEL:-gemini-4-neon-medium} --effort ${MADO_AGY_EFFORT:-medium} --settings <that file>
# The default agy dir is realpath(~/.mado)/herdr/agy-auditor. Never the skip-permissions flag.
# Exit 0 prints `started agy-auditor on <pane>: settings <file>` and `argv: <agy argv>`; exit 1 `NOT STARTED agy-auditor
# on <pane>: <reason>`; exit 2 `start-agy-auditor: refused: <reason>` (or usage) before anything is written or started:
# a bad pane or argument, an agy dir that is not absolute, missing, under /tmp or inside the pane workspace (the
# workspace write deny would cover the reports), `herdr agent list`/`pane get` failing, or an agent already on the pane.
MADO_START_DIR=$(cd "$(dirname "$0")" && pwd -P) exec python3 -B - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys

HERE = os.environ["MADO_START_DIR"]
TEMPLATE = os.path.join(os.path.dirname(HERE), "references", "agy-auditor-permissions.json")
USAGE = "usage: start-agy-auditor.sh <pane wN:pX> [--agy-dir <dir>]"
PANE = re.compile(r"w[0-9]+:p[0-9A-Za-z]+")
SAFE_ARG = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
SKIP_FLAG = "--dangerously-" + "skip-permissions"


class Refused(Exception):
    pass


class NotStarted(Exception):
    pass


def usage():
    print(USAGE, file=sys.stderr)
    sys.exit(2)


def inside(path, root):
    return path == root or path.startswith(root.rstrip(os.sep) + os.sep)


def herdr_json(*args):
    try:
        result = subprocess.run(["herdr", *args], text=True, capture_output=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise Refused(f"herdr {' '.join(args[:2])} unavailable ({type(exc).__name__})") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:160]
        raise Refused(f"herdr {' '.join(args[:2])} failed ({detail or result.returncode})")
    try:
        return json.loads(result.stdout)["result"]
    except (KeyError, TypeError, ValueError) as exc:
        raise Refused(f"herdr {' '.join(args[:2])} output is not readable") from exc


def settings_for(agy, workspace):
    with open(TEMPLATE, encoding="utf-8") as handle:
        template = json.load(handle)
    values = {"ROUNDS_DIR": os.path.join(agy, "rounds"), "REPORTS_DIR": os.path.join(agy, "reports"), "WORKSPACE": workspace}

    def fill(entry):
        def one(match):
            if match.group(1) not in values:
                raise Refused(f"the permission template has an unknown placeholder {match.group(0)}")
            return values[match.group(1)]
        return re.sub(r"\{\{([A-Z_]+)\}\}", one, entry)

    return {"agentMode": template["agentMode"], "toolPermission": template["toolPermission"],
            "permissions": {k: [fill(e) for e in v] for k, v in template["permissions"].items()}}


def main():
    argv = sys.argv[1:]
    if not argv or not PANE.fullmatch(argv[0]):
        usage()
    pane, rest, opts = argv[0], argv[1:], {}
    while rest:
        if rest[0] != "--agy-dir" or "--agy-dir" in opts or len(rest) < 2 or not rest[1]:
            usage()
        opts["--agy-dir"], rest = rest[1], rest[2:]
    model = os.environ.get("MADO_AGY_MODEL") or "gemini-4-neon-medium"
    effort = os.environ.get("MADO_AGY_EFFORT") or "medium"
    if not SAFE_ARG.fullmatch(model) or not SAFE_ARG.fullmatch(effort):
        raise Refused("MADO_AGY_MODEL and MADO_AGY_EFFORT must be single plain words")
    given = opts.get("--agy-dir") or os.path.join(os.path.realpath(os.path.expanduser("~/.mado")), "herdr", "agy-auditor")
    if not os.path.isabs(given):
        raise Refused(f"agy dir {given} is not an absolute path")
    agy = os.path.realpath(given)
    if any(inside(agy, t) for t in ("/tmp", "/private/tmp")):
        raise Refused(f"agy dir {agy} is under /tmp; use the agy-auditor folder")
    if not os.path.isdir(agy):
        raise Refused(f"agy dir {agy} is not a directory")
    agents = herdr_json("agent", "list").get("agents")
    if not isinstance(agents, list):
        raise Refused("herdr agent list output is not readable")
    on_pane = [a for a in agents if isinstance(a, dict) and a.get("pane_id") == pane]
    if on_pane:
        raise Refused(f"pane {pane} already runs {on_pane[0].get('agent')} ({on_pane[0].get('name')}); quit it so the pane "
                      "is at its shell prompt, then start again")
    if any(isinstance(a, dict) and a.get("name") == "agy-auditor" for a in agents):
        raise Refused("another pane already has an agent named agy-auditor")
    info = herdr_json("pane", "get", pane).get("pane") or {}
    cwd = info.get("foreground_cwd") or info.get("cwd")
    if not isinstance(cwd, str) or not os.path.isabs(cwd):
        raise Refused(f"pane {pane} has no absolute working directory")
    workspace = os.path.realpath(cwd)
    if inside(agy, workspace) or inside(workspace, agy):
        raise Refused(f"agy dir {agy} and the pane workspace {workspace} overlap; the workspace write deny would cover "
                      "the reports (or the rounds would be the workspace)")

    settings = settings_for(agy, workspace)
    path = os.path.join(agy, "agy-auditor-settings.json")
    for sub in ("rounds", "reports"):
        os.makedirs(os.path.join(agy, sub), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(settings, indent=2) + "\n")
    os.replace(tmp, path)

    agy_args = ["--model", model, "--effort", effort, "--settings", path]
    assert SKIP_FLAG not in agy_args
    try:
        result = subprocess.run(["herdr", "agent", "start", "agy-auditor", "--kind", "agy", "--pane", pane, "--timeout", "120000",
                                 "--", *agy_args], text=True, capture_output=True, timeout=150)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise NotStarted(f"herdr agent start failed ({type(exc).__name__})") from exc
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().replace("\n", " ")[:160]
        raise NotStarted(f"herdr agent start failed ({detail or result.returncode})")
    try:
        procs = herdr_json("pane", "process-info", "--pane", pane)["process_info"]["foreground_processes"]
        argv_seen = procs[0]["argv"]
    except (Refused, KeyError, IndexError, TypeError) as exc:
        raise NotStarted("cannot read the agy argv back from herdr pane process-info") from exc
    if argv_seen != ["agy", *agy_args]:
        raise NotStarted(f"the pane runs {' '.join(map(str, argv_seen))}, not agy with the agy-auditor settings")
    print(f"started agy-auditor on {pane}: settings {path}")
    print(f"argv: {' '.join(argv_seen)}")
    return 0


try:
    sys.exit(main())
except Refused as exc:
    print(f"start-agy-auditor: refused: {exc}", file=sys.stderr)
    sys.exit(2)
except NotStarted as exc:
    print(f"NOT STARTED agy-auditor on {sys.argv[1]}: {exc}", file=sys.stderr)
    sys.exit(1)
PY
