#!/usr/bin/env bash
# tmux-mobile installer
#
# Installs the scanner daemon + CLI to ~/.tmux-mobile/, registers a launchd
# agent so it starts at login and restarts on crash.
#
# Usage:
#   bash install.sh              # install + start
#   bash install.sh --no-launchd # install files only, don't load launchd
#
# Re-running this is safe: it overwrites scripts and reloads the launchd job.

set -euo pipefail

# ---------------------------------------------------------------------------
# Locate source files

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_DIR="${TMUX_MOBILE_DIR:-$HOME/.tmux-mobile}"
LAUNCH_AGENT_DIR="$HOME/Library/LaunchAgents"
PLIST_NAME="com.user.tmux-mobile.scanner.plist"
PLIST_PATH="$LAUNCH_AGENT_DIR/$PLIST_NAME"
TEMPLATE_PATH="$SCRIPT_DIR/com.user.tmux-mobile.scanner.plist.template"

LOAD_LAUNCHD=1
if [[ "${1:-}" == "--no-launchd" ]]; then
    LOAD_LAUNCHD=0
fi

# ---------------------------------------------------------------------------
# Sanity checks

if ! command -v python3 >/dev/null 2>&1; then
    echo "error: python3 not found in PATH" >&2
    exit 1
fi
PYTHON3="$(command -v python3)"

if ! command -v tmux >/dev/null 2>&1; then
    echo "warning: tmux not found in PATH. Install it with: brew install tmux" >&2
fi

# Detect homebrew prefix for the launchd PATH so the scanner can find tmux.
TMUX_PATH_DIR=""
if command -v tmux >/dev/null 2>&1; then
    TMUX_PATH_DIR="$(dirname "$(command -v tmux)")"
fi
COMBINED_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
for p in /opt/homebrew/bin /usr/local/bin "$TMUX_PATH_DIR"; do
    if [[ -d "$p" ]] && [[ ":$COMBINED_PATH:" != *":$p:"* ]]; then
        COMBINED_PATH="$p:$COMBINED_PATH"
    fi
done

# ---------------------------------------------------------------------------
# Install files

echo "→ installing to $INSTALL_DIR"
mkdir -p "$INSTALL_DIR"

# Copy core files
for f in common.py scanner.py tmux-mobile; do
    src="$SCRIPT_DIR/$f"
    dst="$INSTALL_DIR/$f"
    if [[ ! -f "$src" ]]; then
        echo "error: $src not found" >&2
        exit 1
    fi
    cp "$src" "$dst"
done
chmod +x "$INSTALL_DIR/scanner.py" "$INSTALL_DIR/tmux-mobile"

echo "  ✓ scripts copied"

# ---------------------------------------------------------------------------
# Patch ~/.zshenv so SSH non-interactive sessions can find tmux-mobile + tmux.
#
# macOS SSH non-interactive PATH defaults to `/usr/bin:/bin:/usr/sbin:/sbin`
# — without /opt/homebrew/bin or /usr/local/bin. Both `tmux-mobile` (ours)
# and `tmux` (homebrew) live outside this default. zsh reads .zshenv even
# in non-interactive shells, so it's the right place to extend PATH.
# Idempotent: re-running install.sh won't duplicate the block.

ZSHENV="$HOME/.zshenv"
MARKER="# tmux-mobile: ensure SSH non-interactive sessions can find CLI + tmux"
if [[ -f "$ZSHENV" ]] && grep -q "$MARKER" "$ZSHENV"; then
    echo "  ↷ ~/.zshenv already has tmux-mobile PATH block"
else
    cat >> "$ZSHENV" <<EOF

$MARKER
export PATH="$INSTALL_DIR:/opt/homebrew/bin:/usr/local/bin:\$PATH"
EOF
    echo "  ✓ patched ~/.zshenv with PATH block"
fi

# ---------------------------------------------------------------------------
# Render plist from template

if [[ $LOAD_LAUNCHD -eq 1 ]]; then
    if [[ ! -f "$TEMPLATE_PATH" ]]; then
        echo "error: $TEMPLATE_PATH not found" >&2
        exit 1
    fi
    mkdir -p "$LAUNCH_AGENT_DIR"

    sed \
        -e "s|__PYTHON3__|$PYTHON3|g" \
        -e "s|__INSTALL_DIR__|$INSTALL_DIR|g" \
        -e "s|__PATH__|$COMBINED_PATH|g" \
        "$TEMPLATE_PATH" > "$PLIST_PATH"

    echo "  ✓ launchd plist installed at $PLIST_PATH"

    # ---------------------------------------------------------------------------
    # Load / reload launchd job

    # Unload if already loaded (ignore errors).
    launchctl bootout "gui/$UID/com.user.tmux-mobile.scanner" 2>/dev/null || true
    launchctl unload "$PLIST_PATH" 2>/dev/null || true

    if launchctl bootstrap "gui/$UID" "$PLIST_PATH" 2>/dev/null; then
        echo "  ✓ launchd job bootstrapped (modern)"
    else
        # Fall back to legacy load for older systems
        launchctl load "$PLIST_PATH"
        echo "  ✓ launchd job loaded (legacy)"
    fi
else
    echo "  ↷ skipping launchd registration (--no-launchd)"
fi

# ---------------------------------------------------------------------------
# Quick smoke test

echo ""
echo "→ smoke test"
sleep 2
if [[ -f "$INSTALL_DIR/state.json" ]]; then
    echo "  ✓ state.json present"
    # Write smoke-test python to a tmpfile so we can pipe stdin separately.
    SMOKE_PY="$(mktemp -t tmux-mobile-smoke.XXXXXX.py)"
    cat > "$SMOKE_PY" <<'PYEOF'
import json, sys
s = json.load(sys.stdin)
sessions = s.get("sessions", [])
print(f"  ✓ {len(sessions)} tmux session(s) reported")
for sess in sessions:
    print(f"    • [{sess['id']}] {sess['name']}: status={sess['status']} lines={sess['log_total_lines']}")
PYEOF
    "$INSTALL_DIR/tmux-mobile" get | python3 "$SMOKE_PY" || echo "  (smoke test failed, but daemon may still be starting)"
    rm -f "$SMOKE_PY"
else
    echo "  ⚠ state.json not yet written. Run a few seconds and try:"
    echo "    $INSTALL_DIR/tmux-mobile get"
fi

# ---------------------------------------------------------------------------
# Final hint

cat <<EOF

────────────────────────────────────────────────────────────────
✓ tmux-mobile installed.

Install dir:    $INSTALL_DIR
CLI:            $INSTALL_DIR/tmux-mobile
Daemon log:     $INSTALL_DIR/scanner.log
Daemon stderr:  $INSTALL_DIR/scanner.err

iOS app should invoke commands via SSH like:
    $INSTALL_DIR/tmux-mobile get
    $INSTALL_DIR/tmux-mobile history 0 --tail 2000
    $INSTALL_DIR/tmux-mobile send 0 "hello"

Uninstall:      bash $(realpath "$SCRIPT_DIR/uninstall.sh" 2>/dev/null || echo uninstall.sh)
────────────────────────────────────────────────────────────────
EOF
