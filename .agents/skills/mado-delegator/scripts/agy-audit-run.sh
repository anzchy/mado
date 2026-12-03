#!/bin/bash
# agy-audit-run.sh <settings> <prompt-file> <worktree> <report>
# #1005: the command dispatch-agy-audit.sh runs in the agy-auditor pane (`herdr pane run`). It enters the task worktree,
# writes <report>.started (the prompt's `Report-Task:` line, the pid and the UTC time; the dispatcher's acknowledgment)
# before agy starts, runs agy headless with the round's narrow --settings file, keeps agy's output in <report>.log (and
# on the pane), and writes agy's exit status to <report>.exit (the listener's early end when agy exits without a report).
# agy: ${MADO_AGY_BIN:-agy}; model: ${MADO_AGY_MODEL:-gemini-4-neon-medium}. The argv is exactly
# --model <m> --settings <settings> --print-timeout 45m -p <prompt>; no permission-bypass flag is ever passed.
# The prompt is read with $(cat), so trailing newlines of the prompt file are dropped (the dispatcher writes none).
set -u
if (( $# != 4 )); then
  echo 'usage: agy-audit-run.sh <settings> <prompt-file> <worktree> <report>' >&2
  exit 2
fi
settings=$1 prompt_file=$2 worktree=$3 report=$4
finish() { printf '%s\n' "$1" > "$report.exit"; exit "$1"; }

if ! cd "$worktree" 2>/dev/null; then
  echo "agy-audit-run: cannot enter the worktree $worktree; agy not started" >&2
  finish 2
fi
if ! prompt=$(cat "$prompt_file"); then
  echo "agy-audit-run: cannot read the prompt $prompt_file; agy not started" >&2
  finish 2
fi
task_line=$(printf '%s\n' "$prompt" | grep -m1 -E '^Report-Task: [^[:space:]]+$' || true)
{
  printf '%s\n' "$task_line"
  printf 'pid: %s\n' "$$"
  printf 'started: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$report.started.tmp.$$" && mv -f "$report.started.tmp.$$" "$report.started"

"${MADO_AGY_BIN:-agy}" --model "${MADO_AGY_MODEL:-gemini-4-neon-medium}" --settings "$settings" --print-timeout 45m \
  -p "$prompt" 2>&1 | tee "$report.log"
finish "${PIPESTATUS[0]}"
