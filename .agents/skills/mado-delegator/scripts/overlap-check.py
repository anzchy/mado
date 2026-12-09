#!/usr/bin/env python3
"""overlap-check.py — find combination risk between in-flight branches and main, before the PR-time rebase.

  overlap-check.py [--json] [--upstream origin/main] trial [<branch>…]
      After every merge to main (run `git fetch` first). For each in-flight branch: an in-memory trial merge
      (`git merge-tree`; no worktree is touched) plus the files both the branch and main changed since they split.
        CLEAN    nothing shared
        LEDGER   only docs/feature-ledger.* conflicts; rebase-ledger.sh handles them, so this is not urgent
        OVERLAP  no textual conflict, but both sides changed the same code file (the #134 x #108 shape)
        CODE     textual conflict in code
        MERGED   every commit is already on main (also after gh's rebase merge)
        EMPTY    no commits of its own yet; "uncommitted": true means its worktree has edits the trial cannot see
      OVERLAP or CODE: rebase that branch now, while it is small, then a quick combination check (guide 5.6).
      Exit 0 clean or ledger only, 1 overlap, 2 code conflict, 3 usage.

  overlap-check.py [--json] [--upstream origin/main] claim [--branches <b>…] [--exclude-branch <b>]… [--record <issue>] -- <path>…
      Before dispatch: which in-flight branches already change the files a new brief's "You own" line names
      (a path ending in / matches a directory). A shared hotspot prints HOTSPOT and refuses: sequence the items.
      Ledger paths print HOTSPOT-LEDGER as a warning and do not refuse, because the row-level ledger merge
      handles them. Other shared paths retain the SHARED refusal. Exit 0 clear or ledger-only, 1 refused, 3 usage.
      #930 (from #927): --record <issue> writes <claims>/<issue>.json (issue, paths, upstream and its commit, the
      branches checked, recorded_at) when the claim exits 0, and removes an older record for that issue when it is
      refused. new-task-worktree.sh refuses an issue without one. <claims> is $MADO_CLAIMS_DIR, by default
      ~/.mado/herdr/claims resolved to its real path. The record line goes to stdout, or to stderr with --json.
      #930 fix1 (gpt H3, opus M1/L6): a claim also meets the other issues' records in <claims>, so two issues claimed
      in one wave refuse on a shared hotspot (HOTSPOT  claim #<n>) or path (SHARED   claim #<n>) before either has a
      worktree. A record counts until it is bound to a branch (new-task-worktree.sh adds "branch") and that branch is
      gone or has landed on upstream (rebase, squash or merge commit; #930 fix2); a finished issue's unbound record is
      removed by hand. A claim that
      errors (exit 3) also removes the older record. --exclude-branch leaves the issue's own branch out (a fix round).

Without branch names it checks every branch checked out in a worktree, except main.
"""
import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

LEDGER = {"docs/feature-ledger.md", "docs/feature-ledger.html"}
HOTSPOTS = frozenset(line.strip() for line in Path(__file__).with_name("hotspots.txt").read_text().splitlines()
                     if line.strip() and not line.startswith("#"))


class UsageError(Exception):
    pass


def git(*args, ok=(0,)):
    result = subprocess.run(["git", *args], capture_output=True, text=True)
    if result.returncode not in ok:
        raise UsageError(f"git {' '.join(args)}: {result.stderr.strip()}")
    return result


def resolve(ref):
    if git("rev-parse", "-q", "--verify", f"{ref}^{{commit}}", ok=(0, 1)).returncode:
        raise UsageError(f"unknown branch or commit: {ref}")


def worktree_branches():
    """{branch: worktree path} for every branch checked out in a worktree, except main."""
    found, path = {}, None
    for line in git("worktree", "list", "--porcelain").stdout.splitlines():
        if line.startswith("worktree "):
            path = line[len("worktree "):]
        elif line.startswith("branch refs/heads/") and line != "branch refs/heads/main":
            found[line[len("branch refs/heads/"):]] = path
    return found


def uncommitted(path):
    return bool(git("-C", path, "status", "--porcelain", "--untracked-files=no").stdout.strip())


def merged(upstream, branch):
    return not any(line.startswith("+") for line in git("cherry", upstream, branch).stdout.splitlines())


def changed(a, b):
    # Treat a rename as a deletion plus an addition: dispatch may claim either path.
    return set(git("diff", "--no-renames", "--name-only", a, b).stdout.splitlines())


def renamed_hotspots(*args):
    """A renamed hotspot protects both its old and new path from a concurrent claim."""
    result = set()
    for line in git(*args).stdout.splitlines():
        fields = line.split("\t")
        if len(fields) == 3 and fields[0].startswith("R") and (fields[1] in HOTSPOTS or fields[2] in HOTSPOTS):
            result.update(fields[1:])
    return result


def trial(upstream, branch, path=None):
    resolve(branch)
    report = {"branch": branch, "conflicts": [], "overlap": []}
    if path:
        report["uncommitted"] = uncommitted(path)
    if git("rev-list", "--count", f"{upstream}..{branch}").stdout.strip() == "0":
        return {**report, "status": "EMPTY"}
    if merged(upstream, branch):
        return {**report, "status": "MERGED"}
    result = git("merge-tree", "--write-tree", "--name-only", "--no-messages", upstream, branch, ok=(0, 1))
    conflicts = sorted(set(result.stdout.split()[1:])) if result.returncode else []
    base = git("merge-base", upstream, branch).stdout.strip()
    overlap = sorted((changed(base, branch) & changed(base, upstream)) - LEDGER)
    if any(f not in LEDGER for f in conflicts):
        status = "CODE"
    elif overlap:
        status = "OVERLAP"
    else:
        status = "LEDGER" if conflicts else "CLEAN"
    return {**report, "status": status, "conflicts": conflicts, "overlap": overlap}


def spec_overlap(a, b):
    """The more specific of two claimed paths when they meet (a path ending in / is a directory), else None."""
    if a == b or (a.endswith("/") and b.startswith(a)):
        return b
    if b.endswith("/") and a.startswith(b):
        return a
    return None


def validate_claim_path(path):
    """Keep spelling exact; a final slash alone denotes a directory claim."""
    if not isinstance(path, str) or not path or path.startswith("/") or any(c in path for c in "\n\r\0"):
        raise UsageError(f"invalid repository-relative claim path: {path!r}")
    segments = path[:-1].split("/") if path.endswith("/") else path.split("/")
    if any(segment in ("", ".", "..") for segment in segments):
        raise UsageError(f"invalid repository-relative claim path: {path!r}")
    return path


def landed(upstream, branch):
    """#930 fix2: upstream already holds everything the branch changes (a squash merge): a trial merge of the two
    leaves upstream's own tree."""
    result = git("merge-tree", "--write-tree", "--no-messages", upstream, branch, ok=(0, 1))
    return result.returncode == 0 and result.stdout.split()[:1] == [git("rev-parse", f"{upstream}^{{tree}}").stdout.strip()]


def live(record, upstream):
    """An unbound record is a claim not yet dispatched; a bound one lasts while its branch is in flight.
    #930 fix2 (opus N1): it ends when the branch is gone or has landed on upstream: by rebase (git cherry), by squash
    merge (landed) or by a merge commit (0 ahead, with commits since the recorded upstream_sha). A branch with no
    commit since the claim still counts."""
    branch = record.get("branch")
    if not branch:
        return True
    ref = f"refs/heads/{branch}"
    if git("rev-parse", "-q", "--verify", f"{ref}^{{commit}}", ok=(0, 1)).returncode:
        return False
    if git("rev-list", "--count", f"{upstream}..{ref}").stdout.strip() == "0":
        since = record.get("upstream_sha")
        if not isinstance(since, str) or git("rev-parse", "-q", "--verify", f"{since}^{{commit}}", ok=(0, 1)).returncode:
            return True  # no usable claim commit: cannot tell a fresh branch from a merged one, so it still counts
        return git("rev-list", "--count", f"{since}..{ref}").stdout.strip() == "0"
    return not (merged(upstream, ref) or landed(upstream, ref))


def claimed_elsewhere(upstream, paths, own):
    """#930 fix1: the other issues' live records in <claims> that claim one of these paths."""
    found = []
    directory = claims_dir()
    for file in sorted(directory.glob("*.json")) if directory.is_dir() else []:
        try:
            record = json.loads(file.read_text(encoding="utf-8"))
            issue, theirs = record["issue"], record["paths"]
            if not isinstance(issue, int) or not isinstance(theirs, list) or not all(isinstance(p, str) for p in theirs):
                raise ValueError("bad fields")
            for path in theirs:
                validate_claim_path(path)
        except (OSError, ValueError, KeyError, TypeError, UsageError) as e:
            raise UsageError(f"unreadable claim record {file} ({e}); record that issue's claim again or remove the file") from e
        if issue == own or not live(record, upstream):
            continue
        shared = sorted({s for p in paths for q in theirs if (s := spec_overlap(p, q))})
        if shared:
            report = {"branch": f"claim #{issue}", "shared": shared, "record": str(file)}
            hotspots = sorted(h for h in HOTSPOTS - LEDGER if any(h == s or (s.endswith("/") and h.startswith(s)) for s in shared))
            if hotspots:
                report["hotspots"] = hotspots
            if set(shared) & LEDGER:
                report["ledger"] = sorted(set(shared) & LEDGER)
            found.append(report)
    return found


def claim(upstream, branches, paths):
    def wanted(f):
        return any(f == p or (p.endswith("/") and f.startswith(p)) for p in paths)

    found = []
    worktrees = worktree_branches()
    for branch in branches:
        resolve(branch)
        worktree = worktrees.get(branch)
        pending = set()
        pending_renames = set()
        if worktree:
            pending = set(git("-C", worktree, "diff", "--no-renames", "--name-only", "HEAD").stdout.splitlines())
            pending_renames = renamed_hotspots("-C", worktree, "diff", "--name-status", "-M", "HEAD")
            pending.update(git("-C", worktree, "ls-files", "--others", "--exclude-standard").stdout.splitlines())
        if merged(upstream, branch) and not pending:
            continue
        base = git("merge-base", upstream, branch).stdout.strip()
        committed_renames = renamed_hotspots("diff", "--name-status", "-M", base, branch)
        shared = sorted(f for f in changed(base, branch) | pending if wanted(f))
        if shared:
            report = {"branch": branch, "shared": shared}
            hotspots = sorted(set(shared) & ((HOTSPOTS - LEDGER) | committed_renames | pending_renames))
            ledger = sorted(set(shared) & LEDGER)
            if hotspots:
                report["hotspots"] = hotspots
            if ledger:
                report["ledger"] = ledger
            found.append(report)
    return found


def claims_dir():
    configured = os.environ.get("MADO_CLAIMS_DIR")
    return Path(configured) if configured else Path(os.path.realpath(os.path.expanduser("~/.mado"))) / "herdr" / "claims"


def record_claim(issue, paths, upstream, branches):
    """#930: the dispatch evidence that this issue's claim was clear. Written atomically; returns its path."""
    directory = claims_dir()
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / f"{issue}.json"
    record = {"issue": int(issue), "paths": list(paths), "upstream": upstream,
              "upstream_sha": git("rev-parse", f"{upstream}^{{commit}}").stdout.strip(),
              "branches": sorted(branches), "recorded_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    temporary = directory / f".{issue}.json.{os.getpid()}.tmp"
    temporary.write_text(json.dumps(record, indent=2) + "\n")
    os.replace(temporary, target)
    return target


def drop_claim(issue):
    target = claims_dir() / f"{issue}.json"
    if target.exists() or target.is_symlink():
        target.unlink()
        return target
    return None


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--upstream", default="origin/main")
    sub = parser.add_subparsers(dest="mode", required=True)
    t = sub.add_parser("trial")
    t.add_argument("branches", nargs="*")
    c = sub.add_parser("claim")
    c.add_argument("--branches", nargs="*")
    c.add_argument("--exclude-branch", action="append", default=[])
    c.add_argument("--record", metavar="ISSUE")
    c.add_argument("paths", nargs="+")
    args = parser.parse_args(argv)
    droppable = False
    try:
        if args.mode == "claim" and args.record is not None and not re.fullmatch(r"[1-9][0-9]*", args.record):
            raise UsageError(f"--record needs a positive issue number, got {args.record!r}")
        droppable = args.mode == "claim" and args.record is not None
        if args.mode == "claim":
            for path in args.paths:
                validate_claim_path(path)
        resolve(args.upstream)
        if args.mode == "trial":
            trees = worktree_branches()
            report = [trial(args.upstream, b, trees.get(b)) for b in (args.branches or trees)]
            statuses = {r["status"] for r in report}
            rc = 2 if "CODE" in statuses else 1 if "OVERLAP" in statuses else 0
            lines = [f"{r['status']:8} {r['branch']}" + (f"  conflicts={','.join(r['conflicts'])}" if r["conflicts"] else "")
                     + (f"  overlap={','.join(r['overlap'])}" if r["overlap"] else "")
                     + ("  UNCOMMITTED work not checked" if r.get("uncommitted") else "") for r in report]
        else:
            branches = [b for b in (args.branches or list(worktree_branches())) if b not in args.exclude_branch]
            report = claim(args.upstream, branches, args.paths)
            report += claimed_elsewhere(args.upstream, args.paths, int(args.record) if args.record else None)
            rc = 1 if any(set(r["shared"]) - LEDGER for r in report) else 0
            lines = []
            for r in report:
                if r.get("hotspots"):
                    lines.append(f"HOTSPOT  {r['branch']}  {','.join(r['hotspots'])}; sequence the items")
                if r.get("ledger"):
                    lines.append(f"HOTSPOT-LEDGER  {r['branch']}  {','.join(r['ledger'])}; row-level merge applies")
                ordinary = sorted(set(r["shared"]) - HOTSPOTS - set(r.get("hotspots", [])))
                if ordinary:
                    lines.append(f"SHARED   {r['branch']}  {','.join(ordinary)}")
            lines = lines or ["NONE SHARED"]
            if args.record is not None:
                try:
                    if rc == 0:
                        note = f"claim recorded: {record_claim(args.record, args.paths, args.upstream, branches)}"
                    else:
                        dropped = drop_claim(args.record)
                except OSError as e:
                    raise UsageError(f"cannot write the claim record in {claims_dir()}: {e}") from e
                if rc != 0:
                    note = f"claim not recorded for #{args.record}" + (f"; removed the older record {dropped}" if dropped else "")
                if args.json:
                    print(note, file=sys.stderr)
                else:
                    lines.append(note)
    except UsageError as e:
        print(e, file=sys.stderr)
        if droppable:  # #930 fix1 (opus L6): a claim that could not be checked leaves no clear record behind.
            try:
                dropped = drop_claim(args.record)
            except OSError as drop_error:
                print(f"cannot remove the older record for #{args.record}: {drop_error}", file=sys.stderr)
            else:
                print(f"claim not recorded for #{args.record}" + (f"; removed the older record {dropped}" if dropped else ""), file=sys.stderr)
        return 3
    print(json.dumps(report) if args.json else "\n".join(lines))
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
