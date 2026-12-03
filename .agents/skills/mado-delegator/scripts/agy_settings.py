"""#1005 agy-auditor session settings and argv, shared by start-agy-auditor.sh and dispatch-agy-audit.sh (fix2), so the
file the helper writes and the file the dispatcher expects are filled by one function."""
import json
import os
import re
import subprocess

SETTINGS_NAME = "agy-auditor-settings.json"
PLACEHOLDER = re.compile(r"\{\{([A-Z_]+)\}\}")


def model_effort():
    return (os.environ.get("MADO_AGY_MODEL") or "gemini-4-neon-medium", os.environ.get("MADO_AGY_EFFORT") or "medium")


def settings_path(agy):
    return os.path.join(agy, SETTINGS_NAME)


def expected_argv(agy):
    """The exact argv start-agy-auditor.sh starts agy with."""
    model, effort = model_effort()
    return ["agy", "--model", model, "--effort", effort, "--settings", settings_path(agy)]


def main_checkout(workspace):
    """The real path of the main checkout when the workspace is a git worktree; the workspace itself otherwise."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    try:
        found = subprocess.run(["git", "-C", workspace, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                               capture_output=True, text=True, env=env, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return workspace
    common = found.stdout.strip()
    if found.returncode != 0 or not os.path.isabs(common):
        return workspace
    common = os.path.realpath(common)
    return os.path.dirname(common) if os.path.basename(common) == ".git" else common


def values(agy, workspace):
    """Placeholder values (real paths; agy matches rules against real paths). agy is <mado>/herdr/agy-auditor."""
    return {"ROUNDS_DIR": os.path.join(agy, "rounds"), "REPORTS_DIR": os.path.join(agy, "reports"), "WORKSPACE": workspace,
            "WORKTREES_DIR": os.path.dirname(workspace), "MAIN_CHECKOUT": main_checkout(workspace),
            "DELEGATOR_DIR": os.path.join(os.path.dirname(agy), "delegator"), "SETTINGS": settings_path(agy)}


def fill_settings(template_path, agy, workspace, given=None):
    """The session list: the template without $comment, every placeholder filled. ValueError on an unknown one."""
    with open(template_path, encoding="utf-8") as handle:
        template = json.load(handle)
    known = given if given is not None else values(agy, workspace)

    def fill(entry):
        def one(match):
            if match.group(1) not in known:
                raise ValueError(f"the permission template has an unknown placeholder {match.group(0)}")
            return known[match.group(1)]
        return PLACEHOLDER.sub(one, entry)

    return {"agentMode": template["agentMode"], "toolPermission": template["toolPermission"],
            "permissions": {k: [fill(e) for e in v] for k, v in template["permissions"].items()}}
