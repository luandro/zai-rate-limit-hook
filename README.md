# zai-rate-limit-hook

A Claude Code [Stop hook](https://docs.anthropic.com/en/docs/claude-code/hooks) that automatically waits out Z.ai's 5-hour token quota reset instead of failing immediately.

## The Problem

When using [Z.ai](https://z.ai) (or BigModel) as your Claude Code LLM provider, hitting the 5-hour usage cap produces:

```
API Error: 429
{"error":{"code":"1308","message":"已达到 5 小时的使用上限。您的限额将在 2026-03-28 09:00:28 重置。"}}
```

Claude Code stops. You have to manually wait and restart.

## The Solution

This hook intercepts the Stop event, detects error `1308`, queries the Z.ai quota API to find the exact reset time, sleeps until then (+ 60s buffer), and exits cleanly — so your next Claude Code session starts immediately after the quota resets.

```
Rate limit hit → hook runs → queries Z.ai API → sleeps 6m → Claude Code resumes
```

## Requirements

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI
- `curl` and `jq`
- `ZAI_TOKEN` environment variable (your Z.ai authorization token)
- `ANTHROPIC_BASE_URL` set to a Z.ai endpoint (see below)

## Installation

### Option A: Automatic (recommended)

```bash
git clone https://github.com/your-username/zai-rate-limit-hook
cd zai-rate-limit-hook
./install.sh
```

Then restart Claude Code.

### Option B: Manual

1. Copy the scripts to your hooks directory:

```bash
mkdir -p ~/.claude/hooks/zai-rate-limit
cp rate-limit-waiter.sh zai-usage.sh ~/.claude/hooks/zai-rate-limit/
chmod +x ~/.claude/hooks/zai-rate-limit/*.sh
```

2. Add this to your `~/.claude/settings.json` under `hooks.Stop`:

```json
{
  "matcher": "",
  "hooks": [
    {
      "type": "command",
      "command": "/home/YOUR_USER/.claude/hooks/zai-rate-limit/rate-limit-waiter.sh",
      "timeout": 21600,
      "async": false
    }
  ]
}
```

> Replace `YOUR_USER` with your actual username, or use `$HOME` via the install script.

### Option C: Claude Code slash command

If you have the `update-config` skill installed, paste this into Claude Code:

```
Add a Stop hook that runs ~/.claude/hooks/zai-rate-limit/rate-limit-waiter.sh with timeout 21600 and async false
```

## Configuration

### Environment variables

| Variable | Required | Description |
|----------|----------|-------------|
| `ZAI_TOKEN` | Yes | Your Z.ai authorization token (from the Z.ai dashboard) |
| `ANTHROPIC_BASE_URL` | Yes | Must be `https://api.z.ai/api/anthropic` or `https://open.bigmodel.cn/api/anthropic` |

Add to your shell profile (`~/.zshrc` or `~/.bashrc`):

```bash
export ZAI_TOKEN=your_token_here
export ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic
```

### Getting your ZAI_TOKEN

1. Log into [z.ai](https://z.ai)
2. Go to your account settings / API section
3. Copy your authorization token

## Files

| File | Description |
|------|-------------|
| `rate-limit-waiter.sh` | Claude Code Stop hook — detects 1308, sleeps until reset |
| `zai-usage.sh` | Queries Z.ai quota API, outputs JSON with `nextResetIn` |
| `install.sh` | Installs both scripts and updates `settings.json` |
| `test.sh` | Test suite for the hook logic |

## How It Works

### `rate-limit-waiter.sh`

1. Checks `$ANTHROPIC_BASE_URL` — exits immediately if not a Z.ai endpoint (safe for multi-provider setups)
2. Reads the Stop hook payload from stdin
3. Looks for `"code":"1308"` — exits immediately for any other stop reason
4. Runs `zai-usage.sh` to get `nextResetIn` (e.g. `"6m"`, `"1h 30m"`)
5. Parses the duration into seconds, adds 60s buffer
6. Sleeps, then exits 0

### `zai-usage.sh`

Calls `https://api.z.ai/api/monitor/usage/quota/limit` and returns:

```json
{
  "percentage": "87%",
  "nextResetTimeEpoch": 1774659628502,
  "nextResetIn": "1h 23m"
}
```

You can also use this standalone to check your quota:

```bash
ZAI_TOKEN=your_token ./zai-usage.sh
```

## Testing

```bash
./test.sh
```

The test suite covers:
- Guard clauses (wrong provider, no error code)
- Time parsing for all formats (`6m`, `1h`, `1h 30m`, `45s`)
- Exit behavior with mock `zai-usage.sh`

To manually test the full sleep path (requires `ZAI_TOKEN`):

```bash
echo '{"error":{"code":"1308","message":"test"}}' | \
  ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic \
  ZAI_TOKEN=your_token \
  ./rate-limit-waiter.sh
```

## Troubleshooting

**Hook doesn't trigger**
- Confirm `ANTHROPIC_BASE_URL` is set to a Z.ai URL in your environment
- Check `~/.claude/settings.json` contains the hook under `hooks.Stop`
- Restart Claude Code after editing settings

**`ZAI_TOKEN` not found**
- The hook inherits Claude Code's environment; make sure `ZAI_TOKEN` is exported in your shell profile, not just set interactively

**`zai-usage.sh` returns empty**
- Your token may be invalid or expired
- Test it directly: `ZAI_TOKEN=your_token ./zai-usage.sh`

**Sleep is too long / too short**
- The 60s buffer is hardcoded; edit line `[ "$total" -gt 0 ] && sleep $((total + 60))` in `rate-limit-waiter.sh` to adjust

## Uninstall

```bash
rm -rf ~/.claude/hooks/zai-rate-limit
```

Then remove the corresponding entry from `~/.claude/settings.json`.

## License

MIT
