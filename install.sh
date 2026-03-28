#!/bin/bash
# install.sh — installs the Z.ai rate-limit hook into Claude Code
#
# What it does:
#   1. Copies scripts to ~/.claude/hooks/zai-rate-limit/
#   2. Adds the Stop hook entry to ~/.claude/settings.json
#
# Requirements: jq

set -e

HOOK_DIR="$HOME/.claude/hooks/zai-rate-limit"
SETTINGS="$HOME/.claude/settings.json"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Check dependencies ───────────────────────────────────────────────────────
for cmd in jq curl; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is required but not installed." >&2
    exit 1
  fi
done

# ── Check ZAI_TOKEN ──────────────────────────────────────────────────────────
if [ -z "${ZAI_TOKEN:-}" ]; then
  echo "Warning: ZAI_TOKEN is not set in your environment."
  echo "  Add it to your shell profile (e.g. ~/.zshrc or ~/.bashrc):"
  echo "    export ZAI_TOKEN=your_token_here"
  echo ""
fi

# ── Copy scripts ─────────────────────────────────────────────────────────────
mkdir -p "$HOOK_DIR"
cp "$SCRIPT_DIR/rate-limit-waiter.sh" "$HOOK_DIR/rate-limit-waiter.sh"
cp "$SCRIPT_DIR/zai-usage.sh" "$HOOK_DIR/zai-usage.sh"
chmod +x "$HOOK_DIR/rate-limit-waiter.sh" "$HOOK_DIR/zai-usage.sh"
echo "Installed scripts to $HOOK_DIR"

# ── Update settings.json ─────────────────────────────────────────────────────
if [ ! -f "$SETTINGS" ]; then
  echo '{"hooks":{}}' > "$SETTINGS"
fi

# Check if hook already registered (structurally, not by substring)
if jq -e --arg cmd "$HOOK_DIR/rate-limit-waiter.sh" \
  '.hooks.Stop[]?.hooks[]? | select(.command == $cmd)' \
  "$SETTINGS" > /dev/null 2>&1; then
  echo "Hook already present in $SETTINGS — skipping."
else
  # Inject into Stop array (create it if absent)
  tmp=$(mktemp)
  jq --arg cmd "$HOOK_DIR/rate-limit-waiter.sh" '
    .hooks.Stop //= [] |
    .hooks.Stop += [{
      "matcher": "",
      "hooks": [{
        "type": "command",
        "command": $cmd,
        "timeout": 21600,
        "async": false
      }]
    }]
  ' "$SETTINGS" > "$tmp" && mv "$tmp" "$SETTINGS"
  echo "Added Stop hook to $SETTINGS"
fi

echo ""
echo "Done. Restart Claude Code for the hook to take effect."
echo ""
echo "To verify: run 'cat $SETTINGS | jq .hooks.Stop'"
