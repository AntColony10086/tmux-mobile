#!/usr/bin/env bash
# tmux-mobile uninstaller.
#
# Removes the launchd plist, the data directory, and (with --purge) the
# .zshenv PATH patch installed by earlier versions. Safe to run multiple
# times — every step is idempotent.

set -euo pipefail

LABEL="com.user.tmux-mobile.scanner"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"
DATA_DIR="$HOME/Library/Application Support/tmux-mobile"
CLI_DIR="$HOME/.tmux-mobile"
ZSHENV="$HOME/.zshenv"
MARKER="# tmux-mobile: ensure SSH non-interactive sessions can find CLI + tmux"

purge=false
if [[ "${1:-}" == "--purge" ]]; then
    purge=true
fi

echo "Unloading launchd job (if loaded)..."
launchctl bootout "gui/$(id -u)" "$PLIST_PATH" 2>/dev/null || \
    launchctl unload "$PLIST_PATH" 2>/dev/null || true

if [[ -f "$PLIST_PATH" ]]; then
    echo "Removing $PLIST_PATH"
    rm -f "$PLIST_PATH"
fi

if [[ -d "$DATA_DIR" ]]; then
    echo "Removing $DATA_DIR"
    rm -rf "$DATA_DIR"
fi

if [[ -d "$CLI_DIR" ]]; then
    echo "Removing $CLI_DIR"
    rm -rf "$CLI_DIR"
fi

if $purge; then
    if [[ -f "$ZSHENV" ]] && grep -qF "$MARKER" "$ZSHENV"; then
        echo "Stripping tmux-mobile PATH patch from $ZSHENV"
        # Remove the marker line and the export line right after it.
        tmpfile="$(mktemp)"
        awk -v m="$MARKER" '
            $0 == m { skip = 1; next }
            skip == 1 { skip = 0; next }
            { print }
        ' "$ZSHENV" > "$tmpfile"
        mv "$tmpfile" "$ZSHENV"
    fi
fi

echo "Done. tmux-mobile is uninstalled."
$purge || echo "Pass --purge to also strip the .zshenv PATH patch."
