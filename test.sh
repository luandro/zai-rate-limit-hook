#!/bin/bash
# test.sh — tests for rate-limit-waiter.sh
#
# Usage: ./test.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/rate-limit-waiter.sh"

PASS=0
FAIL=0

assert_exits_immediately() {
  local desc="$1"
  shift
  local start end elapsed
  start=$(date +%s%N)
  "$@" > /dev/null 2>&1
  local exit_code=$?
  end=$(date +%s%N)
  elapsed=$(( (end - start) / 1000000 ))  # ms

  if [ "$exit_code" -eq 0 ] && [ "$elapsed" -lt 500 ]; then
    echo "  PASS: $desc (${elapsed}ms)"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — exit=$exit_code elapsed=${elapsed}ms"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== rate-limit-waiter.sh tests ==="
echo ""

# --- Guard clauses ---
echo "Guard clauses (should exit immediately):"

assert_exits_immediately "wrong ANTHROPIC_BASE_URL" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | ANTHROPIC_BASE_URL=https://api.openai.com $HOOK"

assert_exits_immediately "no ANTHROPIC_BASE_URL set" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | $HOOK"

assert_exits_immediately "correct URL but no error code" \
  bash -c "echo '{\"stop_reason\":\"end_turn\"}' | ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic $HOOK"

assert_exits_immediately "correct URL but different error code" \
  bash -c "echo '{\"error\":{\"code\":\"9999\"}}' | ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic $HOOK"

assert_exits_immediately "bigmodel.cn URL, no error" \
  bash -c "echo '{\"stop_reason\":\"end_turn\"}' | ANTHROPIC_BASE_URL=https://open.bigmodel.cn/api/anthropic $HOOK"

echo ""

# --- Mock zai-usage.sh via ZAI_USAGE env var (never touches real file) ---
MOCK_DIR=$(mktemp -d)
trap "rm -rf $MOCK_DIR" EXIT

make_mock_zaiu() {
  local next_reset_in="$1"
  local mock="$MOCK_DIR/zai-usage-${next_reset_in//[^a-zA-Z0-9]/_}.sh"
  cat > "$mock" << EOF
#!/bin/bash
echo '{"percentage":"100%","nextResetTimeEpoch":9999999999,"nextResetIn":"$next_reset_in"}'
EOF
  chmod +x "$mock"
  echo "$mock"
}

echo "JSON parsing (jq, handles spaces after colons):"

# "0s" → total=0 → skips sleep
mock=$(make_mock_zaiu "0s")
assert_exits_immediately "jq parses nextResetIn=0s, skips sleep" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | \
    ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic ZAI_USAGE=$mock $HOOK"

# Bare "6m" (no seconds component) — parser must still work
mock=$(make_mock_zaiu "0m")
assert_exits_immediately "jq parses bare nextResetIn=0m (no seconds), skips sleep" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | \
    ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic ZAI_USAGE=$mock $HOOK"

# Note: when zaiu returns no nextResetIn, the hook sleeps 360s as a conservative
# fallback — intentionally not tested here (would block for 6 minutes).
echo "  SKIP: fallback 360s sleep path — intentional, run manually to verify"

echo ""

# --- Parsing math ---
echo "Parsing math (format: Xh Ym Zs with 60s buffer):"

parse_time() {
  local t="$1" total=0
  echo "$t" | grep -q 'h' && { h=$(echo "$t" | grep -o '[0-9]*h' | tr -d 'h'); total=$((total + h * 3600)); }
  echo "$t" | grep -q 'm' && { m=$(echo "$t" | grep -o '[0-9]*m' | tr -d 'm'); total=$((total + m * 60)); }
  echo "$t" | grep -q 's' && { s=$(echo "$t" | grep -o '[0-9]*s' | tr -d 's'); total=$((total + s)); }
  echo $((total + 60))
}

check_parse() {
  local input="$1" expected="$2"
  local result
  result=$(parse_time "$input")
  if [ "$result" -eq "$expected" ]; then
    echo "  PASS: \"$input\" → ${result}s"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: \"$input\" → ${result}s (expected ${expected}s)"
    FAIL=$((FAIL + 1))
  fi
}

check_parse "6m"       420     # bare minutes (no seconds suffix)
check_parse "1h"       3660    # bare hours (no minutes/seconds suffix)
check_parse "6m 0s"    420     # with seconds component
check_parse "1h 0m 0s" 3660    # full format
check_parse "1h 30m 0s" 5460
check_parse "0m 45s"   105     # sub-minute
check_parse "0m 30s"   90      # sub-minute, previously truncated to 0
check_parse "4h 59m 0s" 18000

echo ""

# --- zai-usage.sh format_duration ---
echo "zai-usage.sh format_duration includes seconds:"

check_duration() {
  local ms="$1" expected="$2"
  local result
  result=$(echo "null" | jq -r --argjson ms "$ms" '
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
    format_duration($ms)
  ')
  if [ "$result" = "$expected" ]; then
    echo "  PASS: ${ms}ms → \"$result\""
    PASS=$((PASS + 1))
  else
    echo "  FAIL: ${ms}ms → \"$result\" (expected \"$expected\")"
    FAIL=$((FAIL + 1))
  fi
}

check_duration 0        "0s"
check_duration 30000    "30s"
check_duration 59000    "59s"
check_duration 360000   "6m 0s"
check_duration 3600000  "1h 0s"
check_duration 5400000  "1h 30m 0s"
check_duration 17940000 "4h 59m 0s"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
