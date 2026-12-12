#!/usr/bin/env bash
# Cleanly removes all Hands Off runtime data, models, state, and config.
# Note: When the plugin is enabled and removed via the Omarchy menu or
# `omarchy plugin remove gustavo.hands-off`, this cleanup runs automatically.
# Run this script manually only if you removed the plugin while it was disabled.

set -euo pipefail

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/hands-off"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/hands-off"
CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/hands-off.json"
PLUGIN_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/gustavo.hands-off"

# Stop any running watcher process cleanly
pkill -TERM -f "gustavo.hands-off/watcher.py" 2>/dev/null || true

rm -rf -- "$DATA_DIR" "$STATE_DIR" "$CONFIG_FILE"
echo "Removed Hands Off runtime data, state, and config."

if [[ "${1:-}" == "--all" && -e "$PLUGIN_DIR" ]]; then
  if command -v omarchy >/dev/null 2>&1; then
    omarchy plugin remove gustavo.hands-off --yes
  else
    rm -rf -- "$PLUGIN_DIR"
    echo "Removed $PLUGIN_DIR."
  fi
fi
