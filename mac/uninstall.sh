#!/usr/bin/env bash
# tmux-mobile uninstaller — removes daemon, launchd job. Optionally wipes data.

set -euo pipefail

INSTALL_DIR="${TMUX_MOBILE_DIR:-$HOME/.tmux-mobile}"
PLIST_PATH="$HOME/Library/LaunchAgents/com.user.tmux-mobile.scanner.plist"

echo "→ unloading launchd job"
launchctl bootout "gui/$UID/com.user.tmux-mobile.scanner" 2>/dev/null || true
launchctl unload "$PLIST_PATH" 2>/dev/null || true
rm -f "$PLIST_PATH"
echo "  ✓ removed $PLIST_PATH"

if [[ "${1:-}" == "--purge" ]]; then
    echo "→ removing all data ($INSTALL_DIR)"
    rm -rf "$INSTALL_DIR"
    echo "  ✓ removed $INSTALL_DIR"

    # Also strip the .zshenv PATH block we added at install time.
    ZSHENV="$HOME/.zshenv"
    if [[ -f "$ZSHENV" ]] && grep -q "tmux-mobile: ensure SSH" "$ZSHENV"; then
        # Remove the marker line + the export line that follows it + leading blank line.
        TMP="$(mktemp)"
        awk '
            /^# tmux-mobile: ensure SSH/ { skip = 2; if (length(prev) == 0) skip = 3; prev = ""; next }
            skip > 0 { skip--; next }
            { print prev; prev = $0 }
            END { if (length(prev)) print prev }
        ' "$ZSHENV" > "$TMP"
        mv "$TMP" "$ZSHENV"
        echo "  ✓ stripped tmux-mobile PATH block from ~/.zshenv"
    fi
else
    echo "→ keeping data dir $INSTALL_DIR"
    echo "  (pass --purge to remove state.json + log files + .zshenv block)"
fi
echo ""
echo "✓ uninstalled."
