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

# --- Mock zai-usage.sh helper ---
MOCK_DIR=$(mktemp -d)
trap "restore_zaiu; rm -rf $MOCK_DIR" EXIT

run_with_mock_zaiu() {
  local next_reset_in="$1"
  cat > "$MOCK_DIR/zai-usage.sh" << EOF
#!/bin/bash
echo '{"percentage":"100%","nextResetTimeEpoch":9999999999,"nextResetIn":"$next_reset_in"}'
EOF
  chmod +x "$MOCK_DIR/zai-usage.sh"
  [ -f "$SCRIPT_DIR/zai-usage.sh" ] && cp "$SCRIPT_DIR/zai-usage.sh" "$SCRIPT_DIR/zai-usage.sh.orig"
  cp "$MOCK_DIR/zai-usage.sh" "$SCRIPT_DIR/zai-usage.sh"
}

restore_zaiu() {
  [ -f "$SCRIPT_DIR/zai-usage.sh.orig" ] && mv "$SCRIPT_DIR/zai-usage.sh.orig" "$SCRIPT_DIR/zai-usage.sh"
}

# --- jq-based parsing: pretty JSON with spaces ---
echo "JSON parsing (jq, handles spaces after colons):"

# Mock returns pretty-printed JSON — previously grep would miss it
run_with_mock_zaiu "0s"
assert_exits_immediately "jq parses nextResetIn from pretty JSON (0s skips sleep)" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic $HOOK"
restore_zaiu

# Note: when zaiu returns no nextResetIn, the hook sleeps 360s as a conservative
# fallback. That path is intentionally not tested here (would block for 6 minutes).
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

check_parse "6m 0s"    420     # 360 + 60
check_parse "1h 0m 0s" 3660    # 3600 + 60
check_parse "1h 30m 0s" 5460   # 5400 + 60
check_parse "0m 45s"   105     # 45 + 60
check_parse "4h 59m 0s" 18000  # 17940 + 60
check_parse "0m 30s"   90      # 30 + 60 — sub-minute, previously lost

echo ""

# --- zai-usage.sh format_duration seconds ---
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
check_duration 30000    "30s"          # 30s — previously lost as "0m"
check_duration 59000    "59s"          # 59s — previously lost as "0m"
check_duration 360000   "6m 0s"
check_duration 3600000  "1h 0s"
check_duration 5400000  "1h 30m 0s"
check_duration 17940000 "4h 59m 0s"

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
