#!/bin/bash

# Z.ai Usage Script
# Fetches current token quota usage from the Z.ai API.
#
# Requirements:
#   - ZAI_TOKEN env var must be set (your Z.ai authorization token)
#   - curl and jq must be installed
#
# Output (JSON):
#   {
#     "percentage": "100%",
#     "nextResetTimeEpoch": 1774659628502,
#     "nextResetIn": "6m 0s"
#   }
#
# Usage:
#   ZAI_TOKEN=your_token ./zai-usage.sh

ZAI_TOKEN="${ZAI_TOKEN:-}"

if [ -z "$ZAI_TOKEN" ]; then
    echo "Error: ZAI_TOKEN environment variable is not set." >&2
    exit 1
fi

API_URL="https://api.z.ai/api/monitor/usage/quota/limit"

RESPONSE=$(curl -s -X GET "$API_URL" \
  -H "Authorization: $ZAI_TOKEN" \
  -H "Accept-Language: en-US,en" \
  -H "Content-Type: application/json")

echo "$RESPONSE" | jq -r '
  def format_duration(ms):
    if ms <= 0 then "0s"
    else
      (ms / 1000 | floor) as $total_seconds |
      ($total_seconds / 3600 | floor) as $hours |
      (($total_seconds % 3600) / 60 | floor) as $minutes |
      ($total_seconds % 60) as $seconds |
      (if $hours > 0 then ($hours | tostring) + "h " else "" end) +
      (if $minutes > 0 then ($minutes | tostring) + "m " else "" end) +
      ($seconds | tostring) + "s"
    end;

  if .data.limits != null then
    (.data.limits[] | select(.type == "TOKENS_LIMIT")) as $token_limit |
    (now * 1000) as $now_ms |
    ($token_limit.nextResetTime - $now_ms) as $diff_ms |
    {
      percentage: ($token_limit.percentage | tostring + "%"),
      nextResetTimeEpoch: $token_limit.nextResetTime,
      nextResetIn: format_duration($diff_ms)
    }
  else
    empty
  end
'
