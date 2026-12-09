#!/bin/bash
# #901 (owner 2026-11-25): one task, one worktree. Creates ~/Documents/mac-app/picsee-wt/<issue>-<slug> and its branch
# from <base> (default origin/main), installs the Codex implementor role overlay with --codex, writes the dispatch
# marker in the pane home through mark-target.mjs, and prints the paths and the dispatch lines.
# #930 (from #927): it refuses an issue without a recorded overlap claim (overlap-check.py claim --record <issue>; the
# record is <claims>/<issue>.json, <claims> = $MADO_CLAIMS_DIR or ~/.mado/herdr/claims resolved to its real path).
# #930 fix1 (gpt H3, opus M1): a record may be stale (main moved, a later branch or claim took a path), so right before
# the worktree is created the claim is run again on the recorded paths against the current branches and the other
# claims (the task's own branch left out). A refusal or error stops here and removes the record; a clear re-check
# re-records it at the current upstream, and once the worktree exists the record is bound to the task branch.
# #930 fix2: that re-check runs against <base> (the worktree's start), whatever upstream the record names.
# #930 (from #942): before the marker it provisions the new worktree, `npm ci --ignore-scripts` then `xcodegen generate`,
# each under that worktree's scripts/heavy-lock.sh in the foreground (tools first on PATH: $NEW_TASK_TOOL_PATH, default
# ~/.mado/tools/xcodegen/bin:/opt/homebrew/bin; output in <worktree>/.build/provision.log). When a step cannot run or
# leaves no node_modules / Mado.xcodeproj, no marker is written and the exact two commands are printed.
# The delegator runs it from its own checkout: this script's mark-target.mjs and install-role.py are the ones used.
set -u
usage='usage: new-task-worktree.sh <issue> <slug> [<base>] --pane-home <path> --task <Report-Task> --handoff <absolute-path> [--branch <name>] [--existing-branch] [--codex] [--pane <wN:pM>] [--brief <path>] [--root <dir>]'
die() { echo "new-task-worktree: $*" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd -P)
mark_target="$here/../../mado-verify/scripts/mark-target.mjs"
install_role="$here/../../../../scripts/codex-rules/install-role.py"

positional=() pane_home='' task='' handoff='' branch='' existing=0 codex=0 pane='<pane>' brief='<brief>'
root="$HOME/Documents/mac-app/picsee-wt"
while (( $# )); do
  case "$1" in
    --pane-home|--task|--handoff|--branch|--pane|--brief|--root)
      (( $# >= 2 )) || die "$1 needs a value; $usage"
      case "$1" in
        --pane-home) pane_home=$2 ;; --task) task=$2 ;; --handoff) handoff=$2 ;; --branch) branch=$2 ;;
        --pane) pane=$2 ;; --brief) brief=$2 ;; --root) root=$2 ;;
      esac
      shift 2 ;;
    --existing-branch) existing=1; shift ;;
    --codex) codex=1; shift ;;
    -*) die "unknown option $1; $usage" ;;
    *) positional+=("$1"); shift ;;
  esac
done
(( ${#positional[@]} >= 2 && ${#positional[@]} <= 3 )) || die "$usage"
issue=${positional[0]} slug=${positional[1]} base=${positional[2]:-origin/main}
[[ $issue =~ ^[1-9][0-9]*$ ]] || die "issue must be a positive number, got '$issue'"
[[ $slug =~ ^[a-z0-9][a-z0-9.-]*$ && $slug != *..* ]] || die "slug must be lowercase letters, digits, '.' or '-', got '$slug'"
[[ -n $pane_home && -n $task && -n $handoff ]] || die "--pane-home, --task and --handoff are required; $usage"
[[ $handoff == /* ]] || die "--handoff must be an absolute path"
[[ -d $root ]] || die "root $root is not a directory"
root=$(cd "$root" && pwd -P)
# #930: dispatch needs this issue's recorded overlap claim; nothing is created without one.
claims=${MADO_CLAIMS_DIR:-}
if [[ -z $claims ]]; then
  claims=$HOME/.mado/herdr/claims
  [[ -d $HOME/.mado ]] && claims=$(cd "$HOME/.mado" && pwd -P)/herdr/claims
fi
claim_file=$claims/$issue.json
claim_out=$(python3 - "$claim_file" "$issue" "$here/overlap-check.py" <<'PY' 2>/dev/null
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location("overlap_check", sys.argv[3])
overlap_check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(overlap_check)
record = json.load(open(sys.argv[1], encoding="utf-8"))
paths, upstream = record.get("paths"), record.get("upstream", "origin/main")
if record.get("issue") != int(sys.argv[2]) or not isinstance(paths, list) or not paths \
        or not all(isinstance(p, str) for p in paths) \
        or not isinstance(upstream, str) or not upstream or "\n" in upstream:
    sys.exit(1)
try:
    for path in paths:
        overlap_check.validate_claim_path(path)
except overlap_check.UsageError:
    sys.exit(1)
print("\n".join([upstream, *paths]))
PY
) || die "no recorded overlap claim for #$issue in $claims; run .agents/skills/mado-delegator/scripts/overlap-check.py claim --record $issue -- <path>… with the brief's \"You own\" paths first (sequence the items on HOTSPOT or SHARED)"
claim_upstream='' claim_list=()
while IFS= read -r line; do
  if [[ -z $claim_upstream ]]; then claim_upstream=$line; else claim_list+=("$line"); fi
done <<<"$claim_out"
claim_paths=$(IFS=,; echo "${claim_list[*]}")
target="$root/$issue-$slug"
branch=${branch:-task/$issue-$slug}

# The task worktree is never the pane home (pane homes hold the pane identity and the dispatch marker only).
home_abs=$pane_home
[[ -d $pane_home ]] && home_abs=$(cd "$pane_home" && pwd -P)
[[ $home_abs != "$target" ]] || die "$target is the pane home $pane_home; pane homes hold the pane identity only, a task needs its own worktree"
[[ ! -e $target && ! -L $target ]] || die "$target already exists; a new task gets a new worktree (a fix round continues in its own task worktree without this helper)"
[[ -d $pane_home ]] || die "pane home $pane_home is not a directory"
top=$(git -C "$home_abs" rev-parse --show-toplevel 2>/dev/null) || die "pane home $pane_home is not a git worktree"
[[ $(cd "$top" && pwd -P) == "$home_abs" ]] || die "pane home $pane_home is not a worktree root"
git check-ref-format --branch "$branch" >/dev/null 2>&1 || die "invalid branch name $branch"
# #930 fix2 (gpt confirm1 F1): the re-check runs against <base>, the commit the worktree is created from, never the
# record's own "upstream" (a record naming another in-flight branch would count that branch as merged into itself).
git -C "$home_abs" rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "base $base is not a commit (git fetch origin first for origin/main)"
[[ $claim_upstream == "$base" ]] || echo "new-task-worktree: the claim for #$issue was recorded against $claim_upstream; re-checking it against the base $base" >&2
recheck=$(cd "$home_abs" && MADO_CLAIMS_DIR=$claims python3 "$here/overlap-check.py" --upstream "$base" claim \
  --record "$issue" --exclude-branch "$branch" -- "${claim_list[@]}" 2>&1)
rc=$?
(( rc == 0 )) || die "claim for #$issue no longer clear against current branches (overlap-check exit $rc); nothing was created:
$recheck"
recheck_sha=$(git -C "$home_abs" rev-parse "$base^{commit}")

if git -C "$home_abs" show-ref --verify --quiet "refs/heads/$branch"; then
  (( existing )) || die "branch $branch already exists; pass --existing-branch to move that task's fix round into $target, or choose another --branch"
  add=(worktree add -q "$target" "$branch")
else
  (( ! existing )) || die "--existing-branch given but branch $branch does not exist"
  # A dirty base: the base is a local branch whose worktree has uncommitted tracked changes the new task would miss,
  # or HEAD (@), which names the pane home's own checkout (#901 fix1).
  if [[ $base == HEAD || $base == @ ]]; then
    [[ -z $(git -C "$home_abs" status --porcelain --untracked-files=no 2>/dev/null) ]] \
      || die "base $base has uncommitted changes in $home_abs; commit them or pick another base"
  elif git -C "$home_abs" show-ref --verify --quiet "refs/heads/$base"; then
    wt=''
    while IFS= read -r line; do
      case "$line" in
        "worktree "*) wt=${line#worktree } ;;
        "branch refs/heads/$base")
          [[ -z $(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null) ]] \
            || die "base $base has uncommitted changes in $wt; commit them or pick another base" ;;
      esac
    done < <(git -C "$home_abs" worktree list --porcelain)
  fi
  add=(worktree add -q -b "$branch" "$target" "$base")
fi
git -C "$home_abs" "${add[@]}" || die "git worktree add failed for $target"
python3 - "$claim_file" "$branch" <<'PY' || die "cannot bind the claim record $claim_file to $branch; the worktree exists, no dispatch marker was written"
import json, os, sys
path, branch = sys.argv[1:]
with open(path, encoding="utf-8") as handle:
    record = json.load(handle)
record["branch"] = branch
temporary = f"{path}.{os.getpid()}.tmp"
with open(temporary, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(record, indent=2) + "\n")
os.replace(temporary, path)
PY

if (( codex )); then
  python3 "$install_role" --worktree "$target" --role implementor >/dev/null \
    || die "role overlay install failed in $target; the worktree exists, fix the overlay and run mark-target.mjs by hand"
fi
# Every printed argument is shell-quoted so a line copied as printed parses back to the same arguments (paths with
# spaces, a brief path with a quote); plain tokens stay bare.
q() {
  if [[ $1 =~ ^[A-Za-z0-9_./:@%+=,-]+$ ]]; then printf '%s' "$1"
  else local s=${1//\'/\'\\\'\'}; printf "'%s'" "$s"; fi
}

# #930 (from #942): the first receipt needs the Xcode project and the first owner-gates preflight needs node_modules.
tool_path=${NEW_TASK_TOOL_PATH:-$HOME/.mado/tools/xcodegen/bin:/opt/homebrew/bin}
provision_log=$target/.build/provision.log
provision_failed() {
  die "provisioning failed in $target: $1 (log $provision_log). The worktree exists; no dispatch marker was written. Provision it with these two commands, then write the marker with mark-target.mjs:
  (cd $(q "$target") && scripts/heavy-lock.sh npm ci --ignore-scripts)
  (cd $(q "$target") && PATH=$(q "$tool_path"):\$PATH scripts/heavy-lock.sh xcodegen generate)"
}
[[ -f $target/scripts/heavy-lock.sh && -x $target/scripts/heavy-lock.sh ]] \
  || provision_failed "no executable scripts/heavy-lock.sh; nothing is provisioned outside the heavy lock"
mkdir -p "$target/.build" || provision_failed "cannot create $target/.build"
(cd "$target" && PATH="$tool_path:$PATH" scripts/heavy-lock.sh npm ci --ignore-scripts) >"$provision_log" 2>&1 \
  || provision_failed "npm ci --ignore-scripts exited $?"
[[ -d $target/node_modules ]] || provision_failed "npm ci --ignore-scripts left no node_modules"
(cd "$target" && PATH="$tool_path:$PATH" scripts/heavy-lock.sh xcodegen generate) >>"$provision_log" 2>&1 \
  || provision_failed "xcodegen generate exited $?"
[[ -d $target/Mado.xcodeproj ]] || provision_failed "xcodegen generate left no Mado.xcodeproj"

marker=$(node "$mark_target" "$home_abs" "$target" "$issue" "$task" "$handoff" "$branch") \
  || die "mark-target.mjs refused $target (above); the worktree exists, fix the cause and run mark-target.mjs again"

name=$(basename "$home_abs")
prompt="New task: Worktree: $target (branch $branch; one task, one worktree, work only there). Read and follow $brief. Do not push."
echo "worktree: $target"
echo "branch: $branch"
echo "marker: $marker"
echo "provisioned: node_modules, Mado.xcodeproj (npm ci --ignore-scripts, xcodegen generate under the heavy lock; log $provision_log)"
echo "claim: $claim_file paths=$claim_paths"
echo "claim re-checked: clear against current branches at $base $recheck_sha; bound to $branch"
if (( codex )); then
  echo "overlay: $target/.codex/rules/picsee-role.rules"
  echo "dispatch (Codex): .agents/skills/mado-delegator/scripts/start-fresh-codex.sh $(q "$pane") $(q "$name") --cwd $(q "$home_abs") --task-worktree $(q "$target") --prompt $(q "$prompt")"
else
  echo "dispatch (Claude): herdr pane send-text $(q "$pane") '/clear' && herdr pane send-keys $(q "$pane") Enter; confirm Context 0%; then herdr pane send-text $(q "$pane") $(q "$prompt") && herdr pane send-keys $(q "$pane") Enter"
fi
