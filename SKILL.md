# openclaw-skill-github-watcher

Monitor GitHub PRs and Issues for changes (comments, reviews, CI status, merge conflicts).

## Usage

```bash
scripts/github-watcher.sh [--dry-run] [--json]
```

## Configuration (env vars)

| Variable | Required | Description |
|----------|----------|-------------|
| `GITHUB_WATCH_ITEMS` | ✅ | Comma-separated list: `owner/repo#123,owner/repo#456` |
| `GITHUB_WATCHER_STATE` | | State file path (default: `~/.openclaw-github-watcher-state.json`) |
| `GITHUB_WATCHER_LOG` | | Log file (default: `~/logs/github-watcher.log`) |
| `DRY_RUN` | | Set to `true` to skip state save |
| `OUTPUT_FORMAT` | | `text` (default) or `json` |

## Dependencies

- `gh` CLI (authenticated)
- `jq`

## Output

### Text (default)
```
🔔 GitHub Watcher: 2 change(s) detected
  • owner/repo#123 [pr] Fix bug: comments:5→7 ci:PENDING→SUCCESS
  • owner/repo#456 [issue] Feature request: state:OPEN→CLOSED
```

### JSON (`--json`)
```json
{
  "status": "ok",
  "changes_count": 2,
  "changes": [...]
}
```

## State Tracking

State is persisted in a JSON file to avoid duplicate alerts. Each item tracks:
- **PRs**: comment count, review count, state, mergeable status, CI status
- **Issues**: comment count, state

## OpenClaw Integration

Add as a cron job:
```yaml
cron:
  - name: "GitHub Watcher"
    schedule: "*/30 * * * *"
    command: "scripts/github-watcher.sh --json"
    env:
      GITHUB_WATCH_ITEMS: "anthropics/anthropic-sdk-python#123"
```

Or call from heartbeat checks.
