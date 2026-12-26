#!/bin/zsh
# owner-gates.sh <worktree> <sha> <prefix> [base=origin/main] — the delegator's own rerun of every gate on an
# implementer's head; run this branch's own copy, never a stale checkout. Writes <out>/<prefix>-summary.txt (out defaults to
# ~/.mado/herdr/delegator, override with MADO_GATES_OUT) plus one log per gate. The summary includes
# swift/lcov (or native-input skip), xcodegen, xcodebuild, apptests-retained=<exit> <run>/<fail>,
# apptests-hosted (default skip; OWNER_GATES_HOSTED=1 runs it), apptests compatibility, scoped node
# suite skips, node, ledger, diffcheck, design, failure facts, and DONE after every selected lane finishes.
# Exit 1: one or more lanes failed; every lane still runs and the completed summary prints to stdout.
# A summary without DONE means the run died; treat it as no evidence. Exit 2: bad worktree, head mismatch, tracked
# changes, a rebase/merge/cherry-pick/revert in progress, or (with --branch) another branch (summary says "refused: …" and has no DONE).
# The Swift, xcodegen, Xcode build, App test, node test and browser design jobs go through the worktree's
# scripts/heavy-lock.sh. #1164: every Node-lane node --test (the lane, its rerun, the implementer's source scans) runs
# --test-concurrency=<n>: default 4, OWNER_GATES_NODE_CONCURRENCY=1..8 overrides it (1 is the old serial lane), any other
# value exits 2 before anything is written; the summary records node-concurrency=<n>.
# Preflight checks npm and Playwright prerequisites, then load, memory and competing heavy process names/PIDs
# before any lane. On this four-performance-core mini defaults are load>6, free memory<25%, or VM pressure>1;
# OWNER_GATES_MAX_LOAD, OWNER_GATES_MIN_MEM_FREE, OWNER_GATES_MAX_PRESSURE tune them. MADO_GATES_PREFLIGHT=off
# records a bypass while still printing facts and competitors. A threshold refusal exits 2 with no evidence.
# #892: `--role implementer` (an argument before <worktree>) runs the node lane only when the diff touches scripts/,
# .agents/, .github/ or .claude/; the default role, delegator, always runs it. #916: a skipping implementer run still runs the
# Swift-source scans (source-scans=<exit> files=…). #892 fix1: the environment never picks the
# role; an OWNER_GATES_ROLE left in a shell is ignored with a warning, so the delegator's run cannot inherit a skip.
# A node failure outside the diff gets one rerun of only the failed files (same concurrency) under the
# heavy lock; both attempts go to the summary, and the run stays exit 1 whatever the rerun says.
# #898: a tdd-separation= line (report-only today) and <prefix>-tdd-separation.json follow the node lane.
# #944 / #1119 D: <prefix> is a bare name (a '/' exits 2 before anything is written; the directory is MADO_GATES_OUT). One
# prefix is one run: when <prefix>-summary.txt or any lane log of that prefix already exists, the run exits 2 and writes
# nothing, so an earlier attempt's evidence is never overwritten; rerun with a new prefix such as <prefix>-a2.
# --precheck classifies the pinned diff with the full suite selector: native=1 runs Swift and coverage, native=0 skips them;
# node=1 runs a partial Node selection of affected tests under the heavy lock, node=0 skips it. It keeps the script-identity
# and orphan-lock checks, writes mode=precheck and PRECHECK_DONE, and is never a PR Gates row.
# #1206 (#1205 D01): the full run's App tests follow the selector's app-facing=<0|1> line, the shared decision
# (appFacingAtCommits: committed rules at merge-base and head, a rules-file change forces it, Uncertain runs them) that
# hosted-preaudit.mjs app-facing also prints; the summary keeps its app-facing-reason= line.
set -u
here=${0:A:h}
# #1206 fix2: no Git call in this run reads replace refs or grafts; they move the merge-base (gate-policy.mjs
# NO_HISTORY_REWRITES). The caller's other GIT_* variables stay here; the selector lists the range again without them and
# refuses a difference.
export GIT_NO_REPLACE_OBJECTS=1 GIT_GRAFT_FILE=/dev/null/no-grafts
role=delegator role_source='default (not passed)' expected_branch='' have_branch=0 rebased_from='' have_rebase=0 node_experiment='' seen_experiment=0 precheck=0
# #930: --branch <name> (before <worktree>, with or after --role) refuses a worktree that is not on that branch.
while [[ ${1:-} == --role || ${1:-} == --branch || ${1:-} == --rebased-from || ${1:-} == --node-experiment || ${1:-} == --precheck ]]; do
  if [[ $1 == --role ]]; then
    role=${2:-} role_source=--role
  elif [[ $1 == --precheck ]]; then
    (( precheck == 0 )) || { echo 'owner-gates: repeated --precheck' >&2; exit 2; }
    precheck=1
    shift
    continue
  elif [[ $1 == --branch ]]; then
    expected_branch=${2:-} have_branch=1
  elif [[ $1 == --node-experiment ]]; then
    (( seen_experiment == 0 )) || { echo 'owner-gates: repeated --node-experiment' >&2; exit 2; }
    node_experiment=${2:-} seen_experiment=1
  else
    rebased_from=${2:-} have_rebase=1
  fi
  (( $# >= 2 )) && shift 2 || shift 1
done
(( $# >= 3 )) || { echo "usage: owner-gates.sh [--role implementer|delegator] <worktree> <sha> <prefix> [base]; --precheck selects from the diff (native=1 Swift and coverage; node=1 partial Node) and ends PRECHECK_DONE, not a PR Gates row; --branch <name> refuses another branch; --rebased-from <old-base>..<old-head> carries verified receipts"; exit 2; }
wt=$1 sha=$2 p=$3 base=${4:-origin/main} o=${MADO_GATES_OUT:-$HOME/.mado/herdr/delegator}
(( precheck && seen_experiment )) && { echo 'owner-gates: --precheck and --node-experiment cannot be combined' >&2; exit 2; }
# #1164 (#1145 step 2): one Node-lane concurrency for every node --test below. Unset or empty means 4 (measured on the
# 130-file lane: 1461 s serial, 396-566 s at 4, no failures); anything but 1..8 is refused, never clamped.
node_concurrency=${OWNER_GATES_NODE_CONCURRENCY:-4}
if [[ $node_concurrency != [1-8] ]]; then
  print -r -- "owner-gates: OWNER_GATES_NODE_CONCURRENCY must be an integer from 1 to 8 (got '$node_concurrency'); unset it for the default 4" >&2
  exit 2
fi
if (( seen_experiment )); then
  (( $# <= 4 )) || { echo 'owner-gates: unexpected experiment arguments' >&2; exit 2; }
  [[ $node_experiment == serial || $node_experiment == batches ]] || { echo 'owner-gates: --node-experiment requires serial or batches' >&2; exit 2; }
  [[ $role_source == 'default (not passed)' && $have_rebase == 0 && $base == origin/main ]] ||
    { echo 'owner-gates: incompatible Node experiment options or base' >&2; exit 2; }
fi
[[ $o == /* ]] || o=${o:A}
[[ $wt == /* ]] || wt=${wt:A}
# #944: the prefix is a file-name stem under the output directory, never a path; the directory is MADO_GATES_OUT.
if [[ -z $p || $p == . || $p == .. || $p == */* ]]; then
  print -r -- "owner-gates: prefix '$p' is a bare name, not a path (e.g. i1119-r2); choose the directory with MADO_GATES_OUT=<dir>" >&2
  exit 2
fi
(( precheck )) && p=$p-precheck
# #1119 D: one prefix is one run. An earlier run's summary or log under this prefix is evidence (a refusal or a run that
# died included), so the run is refused before anything is written; use a new prefix (i1119 -> i1119-a2) for another attempt.
for artifact in summary.txt diff.nul tdd-separation.json \
    {select,swift,lcov,xcodegen,xcodebuild,apptests-retained,apptests-hosted,source-scans,node,node-rerun,tdd-separation,design}.log; do
  if [[ -e $o/$p-$artifact || -L $o/$p-$artifact ]]; then
    print -r -- "owner-gates: refused: $o/$p-$artifact exists from an earlier run; nothing was overwritten. Rerun with a new prefix (e.g. $p-a2)" >&2
    exit 2
  fi
done
if [[ -e $o/$p-attempt || -L $o/$p-attempt || -e $o/.$p-claim || -L $o/.$p-claim ]]; then
  print -r -- "owner-gates: refused: $o/$p-attempt exists from an earlier run; nothing was overwritten" >&2
  exit 2
fi
# The first scan protects old evidence. A competing invocation can finish between
# that scan and mkdir claim, so repeat it after the exclusive claim is ours.
check_claimed_prefix() {
  local artifact
  for artifact in summary.txt diff.nul tdd-separation.json \
      {select,swift,lcov,xcodegen,xcodebuild,apptests-retained,apptests-hosted,source-scans,node,node-rerun,tdd-separation,design}.log attempt; do
    if [[ -e $o/$p-$artifact || -L $o/$p-$artifact ]]; then
      print -r -- "owner-gates: refused: $o/$p-$artifact appeared before claim; nothing was overwritten" >&2
      return 2
    fi
  done
}
if (( seen_experiment )); then
  mkdir -p "$o" || { echo "owner-gates: cannot create $o" >&2; exit 2; }
  claim="$o/.$p-claim"
  mkdir "$claim" 2>/dev/null || { echo 'owner-gates: experiment prefix already claimed' >&2; exit 2; }
  trap 'rmdir "$claim" 2>/dev/null || true' EXIT
  check_claimed_prefix || exit 2
  mkdir "$o/$p-attempt" 2>/dev/null || { echo "owner-gates: refused: $o/$p-attempt already exists" >&2; exit 2; }
  [[ -d $wt ]] || { echo "owner-gates: no worktree $wt" >&2; exit 2; }
  [[ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" == "$sha" ]] || { echo 'owner-gates: head mismatch' >&2; exit 2; }
  pre_args=()
  (( have_branch )) && pre_args=(--branch "$expected_branch")
  bash "$here/worktree-preconditions.sh" "$wt" "${pre_args[@]}" >/dev/null || { echo 'owner-gates: worktree preconditions failed' >&2; exit 2; }
  [[ -z "$(git -C "$wt" status --porcelain --untracked-files=all)" ]] || { echo 'owner-gates: dirty worktree' >&2; exit 2; }
  export PATH=${OWNER_GATES_TOOL_PATH:-$HOME/.mado/tools/xcodegen/bin:/opt/homebrew/bin}:$PATH
  node "$here/owner-gates-tools.mjs" preflight "$wt" "$0" > "$o/$p-attempt/preflight.txt" 2>&1 || { echo 'owner-gates: experiment preflight failed' >&2; exit 2; }
  node "$here/owner-gates-tools.mjs" load-preflight >> "$o/$p-attempt/preflight.txt" 2>&1 || { echo 'owner-gates: experiment load preflight failed' >&2; exit 2; }
  experiment_base=$(git -C "$wt" merge-base origin/main HEAD) || { echo 'owner-gates: cannot resolve experiment base' >&2; exit 2; }
  experiment_size=8
  [[ $node_experiment == serial ]] && experiment_size=999999
  ( cd "$wt" && node scripts/perf/node-batches.mjs --worktree "$wt" --head "$sha" --base "$experiment_base" \
      --evidence-root "$o/$p-attempt" --batch-size "$experiment_size" --budget-ms 2400000 ) \
    > "$o/$p-attempt/runner.log" 2>&1
  experiment_code=$?
  cat "$o/$p-attempt/runner.log"
  exit $experiment_code
fi
s=$o/$p-summary.txt
mkdir -p "$o" || { echo "owner-gates: cannot create $o" >&2; exit 1; }
claim="$o/.$p-claim"
mkdir "$claim" 2>/dev/null || { echo 'owner-gates: prefix already claimed' >&2; exit 2; }
trap 'rmdir "$claim" 2>/dev/null || true' EXIT
check_claimed_prefix || exit 2
summary_error() { echo "owner-gates: cannot write summary $s" >&2; exit 1; }
mkdir -p "$o" || summary_error
# noclobber: a run started with the same prefix after the check above still cannot truncate the other run's summary.
( set -o noclobber; : > "$s" ) 2>/dev/null || summary_error
# Every later shell artifact open is exclusive, including stderr-only lane setup and rerun logs. Summary
# is this run's own admitted file; its deliberate replacements below use >| explicitly.
set -o noclobber
# OWNER_GATES_TOOL_PATH replaces the tool directories put in front of PATH (tests point it at their fakes).
export PATH=${OWNER_GATES_TOOL_PATH:-$HOME/.mado/tools/xcodegen/bin:/opt/homebrew/bin}:$PATH
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
cd $wt 2>/dev/null || { echo "no worktree $wt" >| $s || summary_error; exit 2; }
[[ "$(git rev-parse HEAD 2>/dev/null)" == "$(git rev-parse "$sha" 2>/dev/null)" ]] || { echo "head mismatch" >| $s || summary_error; exit 2; }
# Gates read the working tree, so refuse anything that is not exactly the committed head (#687a run i687b
# gated a conflict marker mid-rebase). Untracked files (.build, node_modules) are allowed.
refuse() { echo "owner-gates: refused: $1" >| $s || summary_error; echo "owner-gates: refused: $1" >&2; exit 2; }
# #930: the shared preconditions check (worktree-preconditions.sh): a rebase, merge, cherry-pick or revert in progress,
# and with --branch a worktree on another branch or a detached HEAD, are refused before any lane.
pre_args=()
(( have_branch )) && pre_args=(--branch "$expected_branch")
pre=$(bash "$here/worktree-preconditions.sh" "$PWD" "${pre_args[@]}" 2>&1 >/dev/null) || refuse "${pre#preconditions: refused: }"
[[ -z "$(git status --porcelain --untracked-files=no 2>/dev/null)" ]] || refuse "tracked changes in $wt; commit or stash them and rerun in a clean worktree at the head"
[[ $role == delegator || $role == implementer ]] || refuse "--role $role is not implementer or delegator"
role_env=${OWNER_GATES_ROLE:-}
[[ -n $role_env ]] && print -r -- "owner-gates: warning: OWNER_GATES_ROLE=$role_env ignored; the role is --role (now $role)" >&2
hl=$wt/scripts/heavy-lock.sh
export MADO_HEAVY_LOCK_WAIT_SECS=${MADO_HEAVY_LOCK_WAIT_SECS:-3600}
diff_file='' preflight=''
preflight_args=()
(( precheck )) && preflight_args=(--precheck)
# Both modes refuse a foreign script and an orphaned holder before inspecting the range.
preflight=$(node "$here/owner-gates-tools.mjs" preflight "$wt" "$0" "${preflight_args[@]}")
if (( $? != 0 )); then
  echo "refused: $preflight" >| "$s" || summary_error
  exit 2
fi
head_sha=$(git rev-parse --verify 'HEAD^{commit}' 2>/dev/null) || refuse 'cannot resolve head commit'
  main_tip=$(git rev-parse --verify "${base}^{commit}" 2>/dev/null) || refuse "cannot resolve main snapshot $base"
  [[ $head_sha =~ '^[0-9a-f]{40}$' && $main_tip =~ '^[0-9a-f]{40}$' ]] || refuse 'head and main snapshot must be full commit IDs'
  git merge-base --is-ancestor "$main_tip" refs/remotes/origin/main >/dev/null 2>&1 || refuse 'main snapshot is not traceable to origin/main'
  mb=$(git merge-base "$main_tip" "$head_sha" 2>/dev/null) || refuse "cannot compute merge-base of $main_tip and $head_sha"
  [[ $mb =~ '^[0-9a-f]{40}$' ]] || refuse 'merge-base must be a full commit ID'
  # #892 fix1: NUL-delimited raw paths (gate-policy.mjs DIFF_NAME_ARGS); Git's display form quotes non-ASCII paths.
  diff_file=$o/$p-diff.nul
  # #1206 fix1: gitlinks are always listed and replace refs never apply; the selector lists the range again without the
  # caller's GIT_* variables and refuses when the two lists differ, so such a variable can refuse the run but never skip.
  git --no-replace-objects diff --name-only -z --no-renames --ignore-submodules=none "$mb" HEAD > "$diff_file" || refuse "cannot list gated diff"
  # #1206 (#1205 D01): the selector also makes the App-facing decision (appFacingAtCommits on $mb and HEAD with this
  # diff.nul, the same call as hosted-preaudit.mjs app-facing); this script no longer matches paths itself. Its reason
  # (app-facing-reason=…, Uncertain when the policy cannot be read) is kept in <prefix>-select.log and the summary.
  selection=$(node "$here/owner-gates-tools.mjs" select "$diff_file" "$PWD" "$mb" "$head_sha" 2> "$o/$p-select.log") ||
    refuse "cannot classify gated diff: $(head -n 1 "$o/$p-select.log" 2>/dev/null)"
  selection_lines=("${(@f)selection}")
  (( ${#selection_lines} == 5 )) && [[ $selection_lines[1] == native=[01] ]] &&
    [[ $selection_lines[2] == agents=[01] ]] && [[ $selection_lines[3] == tdd=[01] ]] &&
    [[ $selection_lines[4] == node=[01] ]] && [[ $selection_lines[5] == app-facing=[01] ]] ||
    refuse "invalid suite selection; expected native/agents/tdd/node/app-facing each exactly 0 or 1"
  native=${selection_lines[1]#native=}
  agents=${selection_lines[2]#agents=}
  tdd=${selection_lines[3]#tdd=}
  node_selected=${selection_lines[4]#node=}
  app_facing=${selection_lines[5]#app-facing=}
  app_facing_reason=$(grep -m 1 '^app-facing-reason=' "$o/$p-select.log" 2>/dev/null) || app_facing_reason='app-facing-reason=unknown'
# #760: machine facts before any lane. Over a threshold (OWNER_GATES_MAX_LOAD, OWNER_GATES_MIN_MEM_FREE,
# OWNER_GATES_MAX_PRESSURE; defaults in owner-gates-tools.mjs) the run is refused with exit 2: no evidence, not a red lane.
# Facts that cannot be read are noted in the summary and never refuse.
load_facts=$(node "$here/owner-gates-tools.mjs" load-preflight)
if (( $? != 0 )); then
  load_reason=${${(M)${(f)load_facts}:#refuse: *}#refuse: }
  { echo "refused: preflight: ${load_reason:-load preflight failed}"; echo 'result=no evidence'; print -r -- "$load_facts" | grep -v '^refuse: '; } >| "$s" || summary_error
  echo "owner-gates: refused: preflight: ${load_reason:-load preflight failed}" >&2
  exit 2
fi
failed=0
lane_result() {
  local lane=$1 code=$2 detail=${3:-}
  echo "$lane=$code${detail:+ $detail}" >> $s || summary_error
  if (( code != 0 )); then
    failed=1
    local log=$o/$p-$lane.log
    [[ -f "$log" ]] && node "$here/owner-gates-tools.mjs" fact "$lane" "$code" "$log" "$diff_file" >> "$s" || true
  fi
}
# #1151 (#1145 1d): the node on PATH and the worktree's .nvmrc major, as summary lines; a different major only warns.
# CI's setup-node steps are pinned to .nvmrc by owner-gates-tools.test.mjs; this run's node may differ (Homebrew's comes
# first on PATH). An unreadable version or .nvmrc is recorded as `missing` with a warning. Always returns 0.
node_version_lines() {
  local actual declared amajor
  actual=$(node --version 2>/dev/null) || actual=''
  actual=${actual%%$'\n'*}
  [[ $actual =~ '^v[0-9]+(\.[0-9]+)*$' ]] || actual=missing
  declared=''
  [[ -r $1/.nvmrc ]] && declared=$(head -n 1 -- "$1/.nvmrc" 2>/dev/null)
  declared=${${declared//[[:space:]]/}#v}
  declared=${declared%%.*}
  [[ $declared == <-> ]] || declared=missing
  amajor=${${actual#v}%%.*}
  print -r -- "node-version=$actual"
  print -r -- "node-declared=$declared"
  if [[ $actual == missing ]]; then
    print -r -- "node-version-warning=no readable node --version on PATH; .nvmrc declares $declared; warning only (#1151)"
  elif [[ $declared == missing ]]; then
    print -r -- "node-version-warning=no readable Node major in $1/.nvmrc; node is $actual; warning only (#1151)"
  elif [[ $amajor != $declared ]]; then
    print -r -- "node-version-warning=node $actual is major $amajor but .nvmrc declares $declared (CI uses .nvmrc's major); warning only (#1151)"
  fi
  return 0
}
echo "head=$(git rev-parse HEAD)" >| $s || summary_error
print -r -- "main-tip=$main_tip" >> $s || summary_error
print -r -- "merge-base=$mb" >> $s || summary_error
print -r -- "base=$mb" >> $s || summary_error
print -r -- "$app_facing_reason" >> $s || summary_error
if (( precheck )); then
  echo 'mode=precheck' >> $s || summary_error
  echo "precheck-selection=native=$native node=$node_selected (same select as full run; partial lanes only)" >> $s || summary_error
fi
echo "role=$role" >> $s || summary_error
# #898 fix2 (opus L-new-1): the default stays delegator (#892); this line says whether --role was passed, so a run without
# --role (anyone's) is visibly not a `--role delegator` run. Only the delegator's own run is binding.
echo "role-source=$role_source" >> $s || summary_error
[[ -n $role_env ]] && { print -r -- "role-env-ignored=$role_env (OWNER_GATES_ROLE is not read; pass --role implementer)" >> $s || summary_error; }
print -r -- "$preflight" | grep -E '^preflight: stale-owner-records=[0-9]+$' >> "$s" || true
print -r -- "$load_facts" >> "$s" || summary_error
if (( native )); then
node scripts/tdd/unit-lane.mjs > $o/$p-swift.log 2>&1
  swift_code=$?
  if (( swift_code == 65 )); then
    lane_result swift 0
  else
    lane_result swift $swift_code
  fi
  # Re-evaluate the fresh local unit artifact with the same strict evaluator as CI.
  # lcov= is that check's exit code; the next line holds raw and eligible totals.
  if (( swift_code == 65 )); then
    if echo 'coverage failed after Swift tests passed; reevaluating retained evidence' > $o/$p-lcov.log; then
      node scripts/ci/package-coverage-local.mjs --reuse >> $o/$p-lcov.log 2>&1
    fi
    lane_result lcov 1
  elif (( swift_code == 0 )); then
    node scripts/ci/package-coverage-local.mjs --reuse > $o/$p-lcov.log 2>&1
    lane_result lcov $?
  else
    echo "coverage skipped: Swift run failed (exit $swift_code); prior coverage is not current evidence" > $o/$p-lcov.log
    lane_result lcov 1
  fi
else
  echo "swift=skipped (no native inputs)" >> "$s"
  echo "lcov=skipped (no native inputs)" >> "$s"
fi
if (( native )); then
grep -E '^(coverage failed after|Package:|Coverage gate:|Invalid coverage evidence:|- shard=|Uncovered locations:)' $o/$p-lcov.log | tr '\n' ' ' >> $s || summary_error
awk '/^Uncovered locations:/{section=1;next} /^Large LLVM counters/{section=0} section && /^- /{print}' $o/$p-lcov.log | tr '\n' ' ' >> $s || summary_error
echo >> $s || summary_error
fi
if (( precheck )); then
  precheck_node_result() {
    local code=$1 detail=${2:-}
    echo "node=$code${detail:+ $detail}" >> "$s" || summary_error
    if (( code != 0 )); then
      failed=1
      node "$here/owner-gates-tools.mjs" fact node "$code" "$o/$p-node.log" "$diff_file" >> "$s" || true
    fi
  }
  echo "node-concurrency=$node_concurrency" >> "$s" || summary_error
  if (( node_selected )); then
    node_plan=$(node "$here/owner-gates-tools.mjs" precheck-node-suites "$wt" "$diff_file" 2>&1)
    node_setup_code=$?
    if (( node_setup_code == 0 )); then
      node_lines=("${(@f)node_plan}")
      node_counts=${node_lines[1]#partial }
      node_count=${node_counts%%/*} node_total=${node_counts#*/}
      if [[ $node_lines[1] != 'partial '* || $node_count != <-> || $node_total != <-> ]] ||
          (( node_count < 1 || node_count > node_total || ${#node_lines} != 1 + 2 * node_count )); then
        node_setup_code=2
        node_plan='invalid partial Node selection'
      fi
    fi
    if (( node_setup_code == 0 )); then
      node_files=() node_reasons=()
      for (( i=2; i<=${#node_lines}; i+=2 )); do
        [[ $node_lines[i] == 'file '* && $node_lines[i+1] == 'reason '* ]] || { node_setup_code=2; break; }
        file=${node_lines[i]#file } reason=${node_lines[i+1]#reason }
        [[ -n $file && $file != /* && $file != ../* && $file != */../* && -n $reason ]] || { node_setup_code=2; break; }
        node_files+=("$file") node_reasons+=("$reason")
      done
      (( node_setup_code == 0 && ${#node_files} == node_count )) || node_plan='invalid partial Node selection'
    fi
    if (( node_setup_code == 0 )); then
      echo "node-partial=$node_count/$node_total selected (partial selection)" >> "$s" || summary_error
      for (( i=1; i<=${#node_files}; i++ )); do
        print -r -- "node-selected=$node_files[i] reason=$node_reasons[i]" >> "$s" || summary_error
      done
      $hl env -u MADO_HEAVY_LOCK_HELD -u MADO_HEAVY_CONTROL_FD -u MADO_HEAVY_FLOCK_EXPECTED -u MDPRO_HEAVY_LOCK_HELD \
        node --test --test-concurrency=$node_concurrency --test-reporter=spec "${node_files[@]}" > "$o/$p-node.log" 2>&1
      precheck_node_result $?
    else
      print -r -- "$node_plan" > "$o/$p-node.log" || summary_error
      precheck_node_result 70 'partial selection unavailable'
    fi
  else
    echo 'node=skipped (no Node inputs)' >> "$s" || summary_error
  fi
  # #1258: the full Package run prints one line per part; keep them all, else the last Test run line (filtered lanes).
  if (( native )); then grep -E '^unit-lane: part ' "$o/$p-swift.log" >> "$s" || grep -E 'Test run with .* tests' "$o/$p-swift.log" | tail -1 >> "$s" || true; fi
  echo PRECHECK_DONE >> "$s" || summary_error
  cat "$s" || summary_error
  exit $failed
fi
$hl xcodegen generate > $o/$p-xcodegen.log 2>&1; lane_result xcodegen $?
if (( app_facing )); then
  $hl xcodebuild build-for-testing -scheme Mado -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
    -derivedDataPath .build/dd-ci > "$o/$p-xcodebuild.log" 2>&1
  build_code=$?
  lane_result xcodebuild $build_code
  echo "xcodebuild: build-for-testing exit=$build_code" >> "$s"
  if (( build_code == 0 )); then
    env -u MADO_APP_FILTER $hl node scripts/tdd/app-lane.mjs '^MadoAppTests\.' > "$o/$p-apptests-retained.log" 2>&1
    retained_code=$?
  else
    echo "retained: build-for-testing failed (exit $build_code)" > "$o/$p-apptests-retained.log"
    retained_code=$build_code
  fi
  if (( retained_code == 0 )) && ! grep -Eq '^Tests run: [1-9][0-9]*, Failures: 0' "$o/$p-apptests-retained.log"; then
    echo 'apptests-retained: missing positive passing count' >> "$o/$p-apptests-retained.log"
    retained_code=1
  fi
  permission_skips=''
  if (( retained_code == 0 )) && grep -q '^skipped-permission=' "$o/$p-apptests-retained.log"; then
    if (( retained_code == 0 )) &&
       [[ $(grep -c '^skipped-permission=' "$o/$p-apptests-retained.log") == 1 ]] &&
       grep -q '^skipped-permission=2$' "$o/$p-apptests-retained.log" &&
       grep -Eq '^Tests run: [1-9][0-9]*, Failures: 0, Errors: 0, Skipped: 2$' "$o/$p-apptests-retained.log"; then
      permission_skips=' skipped-permission=2'
    else
      echo 'apptests-retained: invalid permission skip evidence' >> "$o/$p-apptests-retained.log"
      retained_code=1
    fi
  fi
  retained_counts=$(sed -nE 's/^Tests run: ([0-9]+), Failures: ([0-9]+).*/\1\/\2/p' "$o/$p-apptests-retained.log" | tail -1)
  lane_result apptests-retained $retained_code "${retained_counts:-0/0}${permission_skips}"
  if [[ ${OWNER_GATES_HOSTED:-0} == 1 ]]; then
    if (( build_code == 0 )); then
      env -u MADO_APP_FILTER $hl node scripts/tdd/app-lane.mjs '^MadoHostedFocusTests\.' > "$o/$p-apptests-hosted.log" 2>&1
      hosted_code=$?
      if (( hosted_code == 0 )) && ! grep -Eq '^Tests run: [1-9][0-9]*, Failures: 0' "$o/$p-apptests-hosted.log"; then
        echo 'apptests-hosted: missing positive passing count' >> "$o/$p-apptests-hosted.log"
        hosted_code=1
      fi
    else
      echo "hosted: build-for-testing failed (exit $build_code)" > "$o/$p-apptests-hosted.log"
      hosted_code=$build_code
    fi
    lane_result apptests-hosted $hosted_code
    grep -E '^Tests run: [0-9]+' "$o/$p-apptests-hosted.log" | tail -1 | sed 's/^/apptests-hosted: /' >> "$s" || true
    if (( retained_code != 0 )); then lane_result apptests $retained_code; else lane_result apptests $hosted_code "$([[ $hosted_code == 0 ]] && echo "${permission_skips# }")"; fi
  else
    echo 'apptests-hosted=skipped (OWNER_GATES_HOSTED=0; hosted CI binding)' >> "$s"
    lane_result apptests $retained_code "${permission_skips# }"
  fi
else
  $hl xcodebuild build -scheme Mado -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -derivedDataPath .build/dd-ci \
    > "$o/$p-xcodebuild.log" 2>&1
  lane_result xcodebuild $?
  echo 'apptests-retained=skipped (no App-facing change)' >> "$s"
  echo 'apptests-hosted=skipped (no App-facing change)' >> "$s"
  echo 'apptests=skip (no App-facing change)' >> "$s"
fi
node_version_lines "$PWD" >> "$s" || summary_error
echo "node-concurrency=$node_concurrency" >> "$s" || summary_error
# #750: the node lane is every node test the workflows run (owner-gates-tools.mjs NODE_LANE, checked against
# .github/workflows by owner-gates-tools.test.mjs) minus the reviewed node-lane-exceptions.json entries, listed in the summary.
# CI runs scripts/agents and scripts/tdd on every PR, so the lane runs them for every diff (i760-fix1).
if [[ $role == implementer ]] && (( ! node_selected )); then
  # #892 (owner 2026-11-25): the implementer skip follows the owner's four prefixes. It is not a proof:
  # node tests also read product files (docs/agents/*.md, AppTests/, Packages/, project.yml and more; static scan in
  # #892 fix1), so a product-only diff can still change a node result. The delegator's run always runs node and is binding.
  echo "node=skipped (implementer run; diff touches no scripts/, .agents/, .github/ or .claude/ path; the delegator's owner-gates run and GitHub CI cover node)" >> "$s" || summary_error
  # #916 WI-4 (item 6, #909): the Swift-source scans (owner-gates-tools.mjs SOURCE_SCANS: the #358 for … where ban, the
  # code-identity scan) still run, so a banned pattern fails the implementer's gate, not only the delegator's node lane.
  # They are light (about 2 s together), so they run outside the heavy lock. A missing scan file fails closed (70).
  scan_setup=$(mktemp "$o/.${p}-source-scans.XXXXXXXX") || summary_error
  if scan_list=$(node "$here/owner-gates-tools.mjs" source-scans "$wt" 2>| "$scan_setup"); then
    rm -f "$scan_setup"
    scan_files=("${(@f)scan_list}")
    node --test --test-concurrency=$node_concurrency --test-reporter=spec "${scan_files[@]}" > "$o/$p-source-scans.log" 2>&1
    lane_result source-scans $? "files=${(j:,:)scan_files}"
  else
    ln "$scan_setup" "$o/$p-source-scans.log" 2>/dev/null || true
    rm -f "$scan_setup"
    lane_result source-scans 70 "files=unavailable"
  fi
else
  node_setup=$(mktemp "$o/.${p}-node-suites.XXXXXXXX") || summary_error
  node_list=$(node "$here/owner-gates-tools.mjs" node-suites "$wt" 2>| "$node_setup")
  node_setup_code=$?
  if (( node_setup_code == 0 )); then
    rm -f "$node_setup"
  node_suites=("${(@f)node_list}")
  echo "node-${node_suites[1]}" >> "$s" || summary_error
  # #891: one node lane at a time on the shared heavy lock (#1164: <n> test files at a time, OWNER_GATES_NODE_CONCURRENCY). Fresh executables written
  # by these tests wait for macOS assessment, so overlapping lanes turned short test deadlines into failures.
  # The lane's tests start their own top-level supervisors, so the four handoff variables are removed at this
  # boundary (CI's scripts/tdd/node-lane.mjs strips its own set for the same reason); without them the inherited
  # control socket is unused, and the tests see the same environment as an unlocked run. A test that used the
  # default lock would wait behind this lane until the lock's 1800 s budget ends the lane (none does today).
  $hl env -u MADO_HEAVY_LOCK_HELD -u MADO_HEAVY_CONTROL_FD -u MADO_HEAVY_FLOCK_EXPECTED -u MDPRO_HEAVY_LOCK_HELD \
    node --test --test-concurrency=$node_concurrency --test-reporter=spec "${(@)node_suites[2,-1]}" > "$o/$p-node.log" 2>&1
  node_code=$?
  lane_result node $node_code
  if (( node_code != 0 )); then
    # #892: one rerun of only the failed files (#1164: same concurrency), for failures outside the diff (owner-gates-tools.mjs rerun-plan).
    # A pass is a flake candidate, never green: the lane stays failed until a reviewed disposition is recorded.
    plan=$(node "$here/owner-gates-tools.mjs" rerun-plan "$o/$p-node.log" "$diff_file" "$PWD") || plan='skip rerun plan failed'
    plan_lines=("${(@f)plan}") rerun_files=() failed_tests=()
    for line in "${plan_lines[@]}"; do
      case $line in
        "file "*) rerun_files+=("${line#file }") ;;
        "test "*) failed_tests+=("${line#test }") ;;
      esac
    done
    if [[ ${plan_lines[1]} == run ]] && (( ${#rerun_files} )); then
      print -r -- "node-attempt1=$node_code log=$p-node.log files=${(j:,:)rerun_files}" >> "$s" || summary_error
      for name in "${failed_tests[@]}"; do print -r -- "node-failed-test=$name" >> "$s" || summary_error; done
      $hl env -u MADO_HEAVY_LOCK_HELD -u MADO_HEAVY_CONTROL_FD -u MADO_HEAVY_FLOCK_EXPECTED -u MDPRO_HEAVY_LOCK_HELD \
        node --test --test-concurrency=$node_concurrency --test-reporter=spec "${rerun_files[@]}" > "$o/$p-node-rerun.log" 2>&1
      rerun_code=$?
      if (( rerun_code == 0 )) && ! { grep -Eq '^ℹ pass [1-9]' "$o/$p-node-rerun.log" && grep -Eq '^ℹ fail 0$' "$o/$p-node-rerun.log"; }; then
        echo 'node-rerun: exit 0 without a passing test; counted as a failure' >> "$o/$p-node-rerun.log"
        rerun_code=1
      fi
      print -r -- "node-rerun=$rerun_code log=$p-node-rerun.log files=${(j:,:)rerun_files}" >> "$s" || summary_error
      if (( rerun_code == 0 )); then
        echo "node-verdict=flaky (attempt1=$node_code rerun=0); red until a reviewed disposition is recorded (exact test, issue, owner, expires, failed attempt $p-node.log)" >> "$s" || summary_error
      else
        echo "node-verdict=failed (attempt1=$node_code rerun=$rerun_code)" >> "$s" || summary_error
      fi
    else
      print -r -- "node-rerun=skipped (${plan_lines[1]#skip })" >> "$s" || summary_error
      echo "node-verdict=failed (attempt1=$node_code; no rerun)" >> "$s" || summary_error
    fi
  fi
  else
    node_log_owned=0
    ln "$node_setup" "$o/$p-node.log" 2>/dev/null && node_log_owned=1
    rm -f "$node_setup"
    (( node_log_owned )) && echo "node: cannot list the node lane (owner-gates-tools.mjs node-suites failed)" >> "$o/$p-node.log"
    lane_result node 70
  fi
fi
# #898: the tdd-separation lane (RED recorded on a clean committed tree). Report-only (gate-policy.mjs TDD_SEPARATION_MODE):
# the lane exits 0 whatever its verdict; once the delegator makes it mandatory, refused, unknown or error exits 1 and the run
# fails. Its JSON (<prefix>-tdd-separation.json) is the evidence input's tddSeparation.
# #898 fix1: OWNER_GATES_ACCEPT_WAIVERS (space-separated <id>@<sha256>) turns the delegator's reviewed waiver claims into
# WAIVED for this run; an implementer-role run never passes them (its run is not binding; a claim stays a claim).
# #898 fix2: OWNER_GATES_ACCEPT_REPLAYS (space-separated <receipt>@<sha256 of the replay file>) binds the delegator's
# reviewed replay files the same way; an unaccepted replay file is only CLAIMED-REPLAY.
sep_accept=()
if [[ -n ${OWNER_GATES_ACCEPT_REPLAYS:-} ]]; then
  if [[ $role == delegator ]]; then
    for token in ${=OWNER_GATES_ACCEPT_REPLAYS}; do sep_accept+=(--accept-replay "$token"); done
  else
    print -r -- "owner-gates: warning: OWNER_GATES_ACCEPT_REPLAYS ignored in the implementer role" >&2
  fi
fi
if [[ -n ${OWNER_GATES_ACCEPT_WAIVERS:-} ]]; then
  if [[ $role == delegator ]]; then
    for token in ${=OWNER_GATES_ACCEPT_WAIVERS}; do sep_accept+=(--accept-waiver "$token"); done
  else
    print -r -- "owner-gates: warning: OWNER_GATES_ACCEPT_WAIVERS ignored in the implementer role" >&2
  fi
fi
sep_rebase=()
[[ -n $rebased_from ]] && sep_rebase=(--rebased-from "$rebased_from")
sep_tmp=$(mktemp "$o/.${p}-tdd-separation.XXXXXXXX") || summary_error
# Resolve the pinned object IDs again at this late lane; never read the moving origin/main or HEAD refs here.
sep_base=$(git rev-parse --verify "${mb}^{commit}" 2>/dev/null) || refuse 'pinned merge-base disappeared before separation'
sep_head=$(git rev-parse --verify "${head_sha}^{commit}" 2>/dev/null) || refuse 'pinned head disappeared before separation'
sep_line=$(node "$here/../../mado-verify/scripts/tdd-separation.mjs" gate --worktree "$wt" --base "$sep_base" --head "$sep_head" \
  --out "$sep_tmp" "${sep_rebase[@]}" "${sep_accept[@]}" 2> "$o/$p-tdd-separation.log")
sep_code=$?
if [[ -s $sep_tmp ]]; then
  if ! ln "$sep_tmp" "$o/$p-tdd-separation.json"; then
    sep_code=1
    sep_line='tdd-separation=error (artifact already exists; earlier evidence preserved)'
  fi
fi
rm -f "$sep_tmp"
sep_line=${sep_line%%$'\n'*}
[[ $sep_line == tdd-separation=* ]] || sep_line="tdd-separation=error (no result line; exit $sep_code; see $p-tdd-separation.log)"
print -r -- "$sep_line" >> "$s" || summary_error
(( sep_code != 0 )) && failed=1
node scripts/ledger/build.mjs --check > /dev/null 2>&1; lane_result ledger $?
git diff --check "$base"..HEAD > /dev/null 2>&1; lane_result diffcheck $?
if [[ ! -d node_modules ]]; then
  echo "design: missing node_modules in $wt; run npm ci --ignore-scripts in this worktree" > $o/$p-design.log
  lane_result design 1
else
  $hl npm run design:check > $o/$p-design.log 2>&1; lane_result design $?
fi
# #1258: both part lines of the full Package run; the last Test run line when there are none.
if (( native )); then grep -E '^unit-lane: part ' $o/$p-swift.log >> $s || grep -E 'Test run with .* tests' $o/$p-swift.log | tail -1 >> $s || true; fi
echo DONE >> $s || summary_error
cat "$s" || summary_error
exit $failed
