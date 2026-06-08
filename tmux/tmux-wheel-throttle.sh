#!/bin/bash
# Throttle tmux copy-mode wheel actions: only forward an event if N ms have
# passed since the last one in this pane. Suppresses trackpad event spam.
#
# Usage: tmux-wheel-throttle.sh <pane_id> <copy-mode-action> [cooldown_ms]
#   tmux-wheel-throttle.sh '%5' page-up 350

PANE="$1"
ACTION="$2"
COOLDOWN_MS="${3:-350}"

LAST_FILE="/tmp/tmux-wt-$USER-${PANE//\%/_}"
NOW=$(perl -MTime::HiRes=time -E 'printf "%d\n", time*1000')
LAST=$(cat "$LAST_FILE" 2>/dev/null || echo 0)
echo "$NOW" > "$LAST_FILE"

if [ $((NOW - LAST)) -gt "$COOLDOWN_MS" ]; then
  tmux send-keys -X -t "$PANE" "$ACTION"
fi
exit 0
