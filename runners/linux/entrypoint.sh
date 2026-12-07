#!/bin/bash
# Starts a private display, then runs one job from the just-in-time runner
# config on standard input. With arguments, runs them instead (for checks).
set -euo pipefail

Xvfb :99 -screen 0 1280x800x24 -nolisten tcp >/tmp/xvfb.log 2>&1 &
export DISPLAY=:99
for _ in $(seq 50); do
  xwininfo -root >/dev/null 2>&1 && break
  sleep 0.1
done
xwininfo -root >/dev/null 2>&1 || { echo "Xvfb didn't start:" >&2; cat /tmp/xvfb.log >&2; exit 1; }

if [ "$#" -gt 0 ]; then
  exec "$@"
fi

# Standard input, not an argument: docker inspect and ps show arguments.
IFS= read -r jitconfig || true
[ -n "$jitconfig" ] || { echo "No runner config on standard input." >&2; exit 2; }
ACTIONS_RUNNER_INPUT_JITCONFIG="$jitconfig" exec ./run.sh
