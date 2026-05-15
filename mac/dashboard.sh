#!/usr/bin/env bash
# tmux-mobile dashboard — show current state in human-readable form.
# Usage: bash mac/dashboard.sh

set -euo pipefail

INSTALL_DIR="${TMUX_MOBILE_DIR:-$HOME/.tmux-mobile}"
CLI="$INSTALL_DIR/tmux-mobile"

if [[ ! -x "$CLI" ]]; then
    echo "error: $CLI not found or not executable" >&2
    echo "       run install.sh first" >&2
    exit 1
fi

DASH_PY="$(mktemp -t tmux-mobile-dash.XXXXXX.py)"
trap "rm -f $DASH_PY" EXIT
cat > "$DASH_PY" <<'PYEOF'
import json, sys, datetime, os
def human_size(n):
    for u in ("B","KB","MB","GB"):
        if n < 1024: return f"{n:.0f}{u}"
        n /= 1024
    return f"{n:.1f}TB"
def human_age(iso):
    try:
        s = iso.rstrip("Z") + "+00:00" if iso.endswith("Z") else iso
        t = datetime.datetime.fromisoformat(s).timestamp()
        delta = max(0, datetime.datetime.now(datetime.timezone.utc).timestamp() - t)
        for v, u in ((60, "s"), (60, "m"), (24, "h"), (365, "d")):
            if delta < v: return f"{int(delta)}{u}"
            delta /= v
        return f"{delta:.1f}y"
    except Exception:
        return "?"
state = json.load(sys.stdin)
DOTS = {"outputting":"🟢","idle":"⚪","gone":"💤","error":"⚠️"}
total = state.get("sessions", [])
print(f"\033[1mtmux-mobile\033[0m  ·  {len(total)} sessions  ·  scanned {human_age(state.get('scanned_at',''))} ago")
print("─" * 60)
for s in total:
    dot = DOTS.get(s.get("status","?"), "?")
    name = s.get("name", "?")
    sid  = s.get("id", "?")
    age  = human_age(s.get("last_change_at",""))
    size = human_size(s.get("log_size_bytes", 0))
    lines = s.get("log_total_lines", 0)
    print(f"  {dot} [\033[36m{sid:>3}\033[0m] \033[1m{name:<24}\033[0m  {lines:>6,} lines · {size:>6} · last change {age}")
    for p in s.get("preview", []):
        print(f"        \033[2m│\033[0m {p[:60]}")
    print()
PYEOF

"$CLI" get | python3 "$DASH_PY"
