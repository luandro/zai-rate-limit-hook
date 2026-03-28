#!/bin/bash
# rate-limit-waiter.sh — Claude Code Stop hook for Z.ai rate limit (error 1308)
#
# When Claude Code hits the 5-hour token cap on Z.ai, it stops with:
#   {"error":{"code":"1308","message":"..."}}
#
# This hook:
#   1. Checks that ANTHROPIC_BASE_URL points to a Z.ai endpoint
#   2. Detects error code 1308 in the Stop event payload
#   3. Calls zai-usage.sh to find out when the quota resets
#   4. Sleeps until reset + 60s buffer
#   5. Exits 0 so Claude Code can resume normally
#
# Requirements:
#   - ZAI_TOKEN env var set (for zai-usage.sh)
#   - ANTHROPIC_BASE_URL set to a Z.ai endpoint
#   - jq and curl installed
#   - zai-usage.sh in the same directory as this script

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ZAI_USAGE="${ZAI_USAGE:-$SCRIPT_DIR/zai-usage.sh}"

# Only activate for Z.ai providers
base_url="${ANTHROPIC_BASE_URL:-}"
if [ "$base_url" != "https://api.z.ai/api/anthropic" ] && \
   [ "$base_url" != "https://open.bigmodel.cn/api/anthropic" ]; then
  exit 0
fi

# Read Stop hook payload from stdin
input=$(cat)

# Only act on error code 1308 (rate limit)
if ! echo "$input" | jq -e '.error.code == "1308"' > /dev/null 2>&1; then
  exit 0
fi

# Get reset time from Z.ai API
zaiu_output=$("$ZAI_USAGE" 2>/dev/null)
next_reset_in=$(echo "$zaiu_output" | jq -r '.nextResetIn // empty' 2>/dev/null)

if [ -z "$next_reset_in" ]; then
  # Fallback: sleep 6 minutes if we can't determine reset time
  sleep 360
  exit 0
fi

# Convert nextResetIn (e.g. "6m", "1h", "1h 30m", "45s") to seconds
total=0
if echo "$next_reset_in" | grep -q 'h'; then
  h=$(echo "$next_reset_in" | grep -o '[0-9]*h' | tr -d 'h')
  total=$((total + h * 3600))
fi
if echo "$next_reset_in" | grep -q 'm'; then
  m=$(echo "$next_reset_in" | grep -o '[0-9]*m' | tr -d 'm')
  total=$((total + m * 60))
fi
if echo "$next_reset_in" | grep -q 's'; then
  s=$(echo "$next_reset_in" | grep -o '[0-9]*s' | tr -d 's')
  total=$((total + s))
fi

# Add 60s buffer to ensure quota has actually reset
[ "$total" -gt 0 ] && sleep $((total + 60))
exit 0
