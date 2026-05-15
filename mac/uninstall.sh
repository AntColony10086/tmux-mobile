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
else
    echo "→ keeping data dir $INSTALL_DIR"
    echo "  (pass --purge to remove state.json + log files)"
fi
echo ""
echo "✓ uninstalled."
