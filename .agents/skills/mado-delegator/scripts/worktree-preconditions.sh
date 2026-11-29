#!/bin/bash
# worktree-preconditions.sh <worktree> [--branch <name>] [--head <sha>] — #930 item 1: the one check that runs before a
# dispatch to an existing worktree (start-fresh-codex.sh --task-worktree, dispatch-audit.sh) and before owner-gates.sh;
# new-task-worktree.sh creates a fresh worktree and runs the claim check instead (fix1, opus L3).
# Refuses, in this order: a path that is not a directory, cannot be entered, or is not a worktree root; a rebase, merge,
# cherry-pick or revert
# in progress (named even mid-rebase, when HEAD is detached); a worktree not on --branch (another branch or a detached
# HEAD; retro 2026-11-27..29: after an aborted rebase the task worktree stayed on main); a HEAD that is not --head.
# Exit 0 prints `preconditions: ok <worktree> branch=<name|detached> head=<sha>`; exit 2 prints
# `preconditions: refused: <reason>` (or the usage) on stderr and nothing on stdout. Read-only: it never changes the worktree.
set -u
usage='usage: worktree-preconditions.sh <worktree> [--branch <name>] [--head <sha>]'
refuse() { echo "preconditions: refused: $*" >&2; exit 2; }
bad_usage() { echo "$usage" >&2; exit 2; }
# Inherited GIT_* variables (a hook's GIT_DIR) must not change which repository is read.
while IFS= read -r name; do unset "$name"; done < <(env | sed -n 's/^\(GIT_[A-Za-z0-9_]*\)=.*/\1/p')

wt='' branch='' head='' have_branch=0 have_head=0
while (( $# )); do
  case "$1" in
    --branch|--head)
      (( $# >= 2 )) && [[ -n $2 && $2 != -* ]] || bad_usage
      if [[ $1 == --branch ]]; then branch=$2 have_branch=1; else head=$2 have_head=1; fi
      shift 2 ;;
    -*) bad_usage ;;
    *) [[ -z $wt ]] || bad_usage; wt=$1; shift ;;
  esac
done
[[ -n $wt ]] || bad_usage

[[ -d $wt ]] || refuse "$wt is not a directory"
abs=$(cd "$wt" 2>/dev/null && pwd -P) && [[ -n $abs ]] || refuse "cannot enter $wt"
top=$(git -C "$abs" rev-parse --show-toplevel 2>/dev/null) || refuse "$abs is not a git worktree"
[[ $(cd "$top" && pwd -P) == "$abs" ]] || refuse "$abs is not a worktree root"

for op in rebase-merge:rebase rebase-apply:rebase MERGE_HEAD:merge CHERRY_PICK_HEAD:cherry-pick REVERT_HEAD:revert; do
  marker=$(git -C "$abs" rev-parse --path-format=absolute --git-path "${op%%:*}" 2>/dev/null) || refuse "cannot read the git directory of $abs"
  [[ -e $marker ]] && refuse "${op#*:} in progress in $abs; finish or abort it and rerun on the committed head"
done

current=$(git -C "$abs" symbolic-ref -q --short HEAD 2>/dev/null) || current=''
if (( have_branch )); then
  [[ -n $current ]] || refuse "$abs has a detached HEAD, expected branch $branch"
  [[ $current == "$branch" ]] || refuse "$abs is on branch $current, expected $branch"
fi
actual=$(git -C "$abs" rev-parse --verify --quiet 'HEAD^{commit}') || actual=''
if (( have_head )); then
  [[ -n $actual ]] || refuse "$abs has no commit at HEAD, expected $head"
  want=$(git -C "$abs" rev-parse --verify --quiet "$head^{commit}") || refuse "expected head $head is not a commit in $abs"
  [[ $actual == "$want" ]] || refuse "head mismatch in $abs: HEAD is $actual, expected $want"
fi
echo "preconditions: ok $abs branch=${current:-detached} head=${actual:-none}"
