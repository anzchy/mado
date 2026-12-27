#!/usr/bin/env bash
# Run heavy jobs under Mado's flock, the one heavy lock (#1260).
# Usage: scripts/heavy-lock.sh <command...>
# MADO_HEAVY_LOCK: persistent file (default ~/.mado/locks/heavy.lock).
# MADO_MDPRO_LOCK / PICSEE_MDPRO_LOCK: ignored. mdpro's directory lock
# (~/.cache/mdpro-heavy.lock) is retired; the tool never touches that path.
# mdpro, stopped since 2026-11-11, must call this tool if it resumes.
# MADO_HEAVY_LOCK_WAIT_SECS: flock wait, default 1800; exits 75.
# MADO_HEAVY_LOCK_KILL_GRACE_SECS: TERM grace before KILL, default 10.
# MADO_HEAVY_LOCK_DRAIN_SECS: post-exit drain bound, default 30; then TERM/grace/KILL + up to 5s.
# MDPRO_HEAVY_LOCK_HELD=1: reverse nesting has no verified handoff; exit 70
# before lock acquisition or launch (#665). Only a nested job under an older
# Mado parent that still sets it, with a verified handoff, is admitted.
# MADO_HEAVY_LOCK_HELD=1: nesting hint; a live parent control FD is required.
# Lock-age alert (#672): when a top-level holder passes its execution budget, the
# supervisor writes $MADO_HEAVY_ALERT_DIR/lock-alerts/<id>.json (default dir
# ~/.mado/herdr/delegator; 0600; command, deadline, pid/pgid, survivor
# state/RSS, retained lock paths) and one attention.log line there. listen-notify.py
# status reports it until the file is moved to lock-alerts/acked/.
# The private status record carries drainExpired; consumers that opt in (Trash lane,
# swift-red receipts) reject a run whose leader exited with surviving descendants.
# The supervisor and guardian hold the descriptor; jobs inherit a registration
# socket but not the flock FD. A registered nested supervisor receives a duplicate.
# `status` / `--status` reports holders without entering the lock queue.
# Never unlink/rename the persistent lock file.
set -euo pipefail
if [[ $# -eq 0 ]]; then
  echo "usage: $0 <command...>" >&2
  exit 64
fi
# Compat window (#556): callers that still export the former-name variables keep working.
# A MADO_* value always wins; remove this loop together with the ~/.picsee symlink.
for legacy in $(compgen -e | grep -E '^PICSEE_(HEAVY|MDPRO)' || true); do
  current="MADO_${legacy#PICSEE_}"
  if [[ -z "${!current+x}" ]]; then export "$current=${!legacy}"; fi
done
exec python3 "$(dirname "$0")/tdd/heavy-lock.py" "$@"
