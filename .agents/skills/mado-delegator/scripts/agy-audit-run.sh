#!/bin/bash
# agy-audit-run.sh <settings> <prompt-file> <worktree> <report>
# #1005: the command dispatch-agy-audit.sh runs in the agy-auditor pane (`herdr pane run`). It enters the task worktree,
# writes <report>.started (the prompt's `Report-Task:` line, the pid and the UTC time; the dispatcher's acknowledgment)
# before agy starts, runs agy headless with the round's narrow --settings file, keeps agy's output in <report>.log (and
# on the pane), and writes agy's exit status to <report>.exit (the listener's early end when agy exits without a report).
# agy: ${MADO_AGY_BIN:-agy}; model: ${MADO_AGY_MODEL:-gemini-4-neon-medium}. The argv is exactly
# --model <m> --settings <settings> --print-timeout 45m -p <prompt>; no permission-bypass flag is ever passed.
# The prompt is read with $(cat), so trailing newlines of the prompt file are dropped (the dispatcher writes none).
# <report>.exit is written exactly once on every path after the arguments are accepted: agy's status, 2 when the
# worktree or the prompt cannot be read, or 128+signal (HUP 129, INT 130, TERM 143) when the runner is interrupted. On a
# signal the runner first ends agy and everything under it (TERM, then KILL after 2 s), so no agy outlives the pane.
# agy runs in a background subshell the runner waits on: bash runs a trap only after a foreground command ends, so a
# foreground agy would delay the trap until agy finished by itself. The subshell keeps the runner's stdin (an async
# command would otherwise get /dev/null) and exits with agy's own status.
set -u
if (( $# != 4 )); then
  echo 'usage: agy-audit-run.sh <settings> <prompt-file> <worktree> <report>' >&2
  exit 2
fi
settings=$1 prompt_file=$2 worktree=$3 report=$4
exit_written=0
job=

finish() {
  if (( ! exit_written )); then
    exit_written=1
    printf '%s\n' "$1" > "$report.exit"
  fi
  exit "$1"
}

# Every live descendant of pid $1 (one ps listing, so the tree is read before anything is reparented).
descendants() {
  ps -A -o pid= -o ppid= | awk -v root="$1" '
    { parent[$1] = $2 }
    END { for (p in parent) { q = p; while ((q in parent) && q != root && q > 1) q = parent[q]; if (q == root && p != root) print p } }'
}

# Ends the agy job and everything under it: TERM first, KILL whatever is still alive after 2 s.
stop_job() {
  [[ -n $job ]] || return 0
  local pids pid i alive
  pids="$job $(descendants "$job")"
  kill -TERM $pids 2>/dev/null
  for (( i = 0; i < 20; i++ )); do
    alive=0
    for pid in $pids; do kill -0 "$pid" 2>/dev/null && alive=1; done
    (( alive )) || break
    sleep 0.1
  done
  kill -KILL $pids 2>/dev/null
  wait "$job" 2>/dev/null
  return 0
}

on_signal() {
  trap '' HUP INT TERM
  stop_job
  finish "$1"
}
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

if ! cd "$worktree" 2>/dev/null; then
  echo "agy-audit-run: cannot enter the worktree $worktree; agy not started" >&2
  finish 2
fi
if ! prompt=$(cat "$prompt_file"); then
  echo "agy-audit-run: cannot read the prompt $prompt_file; agy not started" >&2
  finish 2
fi
task_line=$(printf '%s\n' "$prompt" | grep -m1 -E '^Report-Task: [^[:space:]]+$' || true)
# Create the log before .started: once .started is visible, every file of this run except the report and .exit
# exists, so a refusal snapshot never sees a late runner add one (gate run D10(b)). tee then appends to it.
: > "$report.log"
{
  printf '%s\n' "$task_line"
  printf 'pid: %s\n' "$$"
  printf 'started: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$report.started.tmp.$$" && mv -f "$report.started.tmp.$$" "$report.started"

(
  "${MADO_AGY_BIN:-agy}" --model "${MADO_AGY_MODEL:-gemini-4-neon-medium}" --settings "$settings" --print-timeout 45m \
    -p "$prompt" 2>&1 | tee -a "$report.log"
  exit "${PIPESTATUS[0]}"
) <&0 &
job=$!
wait "$job"
status=$?
job=
finish "$status"
