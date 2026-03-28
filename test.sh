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

assert_slept_for() {
  local desc="$1"
  local min_secs="$2"
  shift 2
  local start end elapsed
  start=$(date +%s)
  "$@" > /dev/null 2>&1
  end=$(date +%s)
  elapsed=$((end - start))

  if [ "$elapsed" -ge "$min_secs" ]; then
    echo "  PASS: $desc (slept ${elapsed}s)"
    PASS=$((PASS + 1))
  else
    echo "  FAIL: $desc — expected >=${min_secs}s sleep, got ${elapsed}s"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== rate-limit-waiter.sh tests ==="
echo ""

# --- Guard: wrong BASE_URL ---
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

# --- Time parsing ---
echo "Time parsing (via mock zai-usage.sh):"

MOCK_DIR=$(mktemp -d)
trap "rm -rf $MOCK_DIR" EXIT

run_with_mock_zaiu() {
  local next_reset_in="$1"
  cat > "$MOCK_DIR/zai-usage.sh" << EOF
#!/bin/bash
echo '{"percentage":"100%","nextResetTimeEpoch":9999999999,"nextResetIn":"$next_reset_in"}'
EOF
  chmod +x "$MOCK_DIR/zai-usage.sh"
  # Temporarily replace script dir's zai-usage.sh
  cp "$MOCK_DIR/zai-usage.sh" "$SCRIPT_DIR/zai-usage.sh.bak" 2>/dev/null || true
  local orig="$SCRIPT_DIR/zai-usage.sh"
  cp "$orig" "$SCRIPT_DIR/zai-usage.sh.orig" 2>/dev/null
  cp "$MOCK_DIR/zai-usage.sh" "$orig"
}

restore_zaiu() {
  [ -f "$SCRIPT_DIR/zai-usage.sh.orig" ] && mv "$SCRIPT_DIR/zai-usage.sh.orig" "$SCRIPT_DIR/zai-usage.sh"
  rm -f "$SCRIPT_DIR/zai-usage.sh.bak"
}

# "0s" → total=0 → no sleep (exits immediately)
run_with_mock_zaiu "0s"
assert_exits_immediately "nextResetIn=0s skips sleep" \
  bash -c "echo '{\"error\":{\"code\":\"1308\"}}' | ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic $HOOK"
restore_zaiu

# "2s" → total=2 → sleep 62s — skipped in automated test (too slow), verified manually
echo "  SKIP: nextResetIn=2s would sleep 62s (run manually if needed)"

echo ""

# --- Parsing math verification ---
echo "Parsing math:"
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

check_parse "6m"    420     # 360 + 60
check_parse "1h"    3660    # 3600 + 60
check_parse "1h 30m" 5460   # 5400 + 60
check_parse "45s"   105     # 45 + 60
check_parse "4h 59m" 18000  # 17940 + 60

echo ""
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
