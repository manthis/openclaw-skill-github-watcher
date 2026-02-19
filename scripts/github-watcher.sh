#!/usr/bin/env bash
# github-watcher.sh — Monitor GitHub PRs and Issues for changes
# Requires: gh CLI (authenticated), jq
set -euo pipefail

# --- Config via env vars ---
WATCH_ITEMS="${GITHUB_WATCH_ITEMS:-}"  # comma-separated: owner/repo#123
STATE_FILE="${GITHUB_WATCHER_STATE:-$HOME/.openclaw-github-watcher-state.json}"
LOG_FILE="${GITHUB_WATCHER_LOG:-$HOME/logs/github-watcher.log}"
DRY_RUN="${DRY_RUN:-false}"
OUTPUT_FORMAT="${OUTPUT_FORMAT:-text}"  # text or json

mkdir -p "$(dirname "$LOG_FILE")" "$(dirname "$STATE_FILE")"

log() { echo "[$(date -Iseconds)] $*" >> "$LOG_FILE"; }
die() { log "ERROR: $*"; echo "ERROR: $*" >&2; exit 1; }

# Parse flags
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=true; shift ;;
    --json|--format) OUTPUT_FORMAT=json; shift ;;
    --items) WATCH_ITEMS="$2"; shift 2 ;;
    --help|-h)
      echo "Usage: github-watcher.sh [--dry-run] [--json] [--items 'owner/repo#123,...']"
      echo "  Env: GITHUB_WATCH_ITEMS=owner/repo#123,owner/repo#456"
      echo "       GITHUB_WATCHER_STATE=path/to/state.json"
      exit 0 ;;
    *) shift ;;
  esac
done

[[ -z "$WATCH_ITEMS" ]] && die "GITHUB_WATCH_ITEMS not set"

# Ensure dependencies
command -v gh &>/dev/null || die "gh CLI not found"
command -v jq &>/dev/null || die "jq not found"

# Load previous state
if [[ -f "$STATE_FILE" ]]; then
  STATE=$(cat "$STATE_FILE")
else
  STATE="{}"
fi

CHANGES="[]"
NEW_STATE="$STATE"

# Process each watch item
IFS=',' read -ra ITEMS <<< "$WATCH_ITEMS"
for item in "${ITEMS[@]}"; do
  item=$(echo "$item" | xargs)  # trim whitespace
  
  # Parse owner/repo#number
  if [[ "$item" =~ ^([^#]+)#([0-9]+)$ ]]; then
    REPO="${BASH_REMATCH[1]}"
    NUMBER="${BASH_REMATCH[2]}"
  else
    log "WARN: Invalid item format: $item (expected owner/repo#123)"
    continue
  fi
  
  ITEM_KEY=$(echo "$item" | tr '/' '_' | tr '#' '_')
  
  # Determine if PR or Issue
  IS_PR=false
  gh pr view "$NUMBER" --repo "$REPO" --json number &>/dev/null && IS_PR=true
  
  if $IS_PR; then
    # Fetch PR details
    DATA=$(gh pr view "$NUMBER" --repo "$REPO" --json "number,title,state,comments,reviews,statusCheckRollup,mergeable,updatedAt" 2>/dev/null) || {
      log "WARN: Failed to fetch PR $item"
      continue
    }
    
    COMMENT_COUNT=$(echo "$DATA" | jq '.comments | length')
    REVIEW_COUNT=$(echo "$DATA" | jq '.reviews | length')
    STATE_VAL=$(echo "$DATA" | jq -r '.state')
    MERGEABLE=$(echo "$DATA" | jq -r '.mergeable // "UNKNOWN"')
    UPDATED=$(echo "$DATA" | jq -r '.updatedAt')
    TITLE=$(echo "$DATA" | jq -r '.title')
    
    # CI status
    CI_STATUS=$(echo "$DATA" | jq -r '
      if (.statusCheckRollup | length) == 0 then "NONE"
      elif [.statusCheckRollup[] | select(.conclusion == "FAILURE")] | length > 0 then "FAILURE"
      elif [.statusCheckRollup[] | select(.status == "IN_PROGRESS" or .status == "QUEUED")] | length > 0 then "PENDING"
      else "SUCCESS"
      end
    ')
    
    # Build current fingerprint
    CURRENT=$(jq -n \
      --arg cc "$COMMENT_COUNT" \
      --arg rc "$REVIEW_COUNT" \
      --arg st "$STATE_VAL" \
      --arg mg "$MERGEABLE" \
      --arg ci "$CI_STATUS" \
      --arg up "$UPDATED" \
      '{comments:$cc, reviews:$rc, state:$st, mergeable:$mg, ci:$ci, updated:$up}')
    
    # Compare with previous state
    PREV=$(echo "$STATE" | jq -r --arg k "$ITEM_KEY" '.[$k] // empty')
    
    if [[ -n "$PREV" ]]; then
      DIFFS=""
      PREV_COMMENTS=$(echo "$PREV" | jq -r '.comments // "0"')
      PREV_REVIEWS=$(echo "$PREV" | jq -r '.reviews // "0"')
      PREV_STATE=$(echo "$PREV" | jq -r '.state // ""')
      PREV_CI=$(echo "$PREV" | jq -r '.ci // ""')
      PREV_MERGEABLE=$(echo "$PREV" | jq -r '.mergeable // ""')
      
      [[ "$COMMENT_COUNT" != "$PREV_COMMENTS" ]] && DIFFS="${DIFFS}comments:${PREV_COMMENTS}→${COMMENT_COUNT} "
      [[ "$REVIEW_COUNT" != "$PREV_REVIEWS" ]] && DIFFS="${DIFFS}reviews:${PREV_REVIEWS}→${REVIEW_COUNT} "
      [[ "$STATE_VAL" != "$PREV_STATE" ]] && DIFFS="${DIFFS}state:${PREV_STATE}→${STATE_VAL} "
      [[ "$CI_STATUS" != "$PREV_CI" ]] && DIFFS="${DIFFS}ci:${PREV_CI}→${CI_STATUS} "
      [[ "$MERGEABLE" != "$PREV_MERGEABLE" ]] && DIFFS="${DIFFS}mergeable:${PREV_MERGEABLE}→${MERGEABLE} "
      
      if [[ -n "$DIFFS" ]]; then
        CHANGE=$(jq -n \
          --arg item "$item" \
          --arg title "$TITLE" \
          --arg type "pr" \
          --arg diffs "$DIFFS" \
          '{item:$item, title:$title, type:$type, changes:$diffs}')
        CHANGES=$(echo "$CHANGES" | jq --argjson c "$CHANGE" '. + [$c]')
        log "CHANGE: $item — $DIFFS"
      fi
    else
      log "NEW: Tracking $item (PR: $TITLE)"
    fi
    
    NEW_STATE=$(echo "$NEW_STATE" | jq --arg k "$ITEM_KEY" --argjson v "$CURRENT" '.[$k] = $v')
    
  else
    # Issue
    DATA=$(gh issue view "$NUMBER" --repo "$REPO" --json "number,title,state,comments,updatedAt" 2>/dev/null) || {
      log "WARN: Failed to fetch issue $item"
      continue
    }
    
    COMMENT_COUNT=$(echo "$DATA" | jq '.comments | length')
    STATE_VAL=$(echo "$DATA" | jq -r '.state')
    UPDATED=$(echo "$DATA" | jq -r '.updatedAt')
    TITLE=$(echo "$DATA" | jq -r '.title')
    
    CURRENT=$(jq -n \
      --arg cc "$COMMENT_COUNT" \
      --arg st "$STATE_VAL" \
      --arg up "$UPDATED" \
      '{comments:$cc, state:$st, updated:$up}')
    
    PREV=$(echo "$STATE" | jq -r --arg k "$ITEM_KEY" '.[$k] // empty')
    
    if [[ -n "$PREV" ]]; then
      DIFFS=""
      PREV_COMMENTS=$(echo "$PREV" | jq -r '.comments // "0"')
      PREV_STATE=$(echo "$PREV" | jq -r '.state // ""')
      
      [[ "$COMMENT_COUNT" != "$PREV_COMMENTS" ]] && DIFFS="${DIFFS}comments:${PREV_COMMENTS}→${COMMENT_COUNT} "
      [[ "$STATE_VAL" != "$PREV_STATE" ]] && DIFFS="${DIFFS}state:${PREV_STATE}→${STATE_VAL} "
      
      if [[ -n "$DIFFS" ]]; then
        CHANGE=$(jq -n \
          --arg item "$item" \
          --arg title "$TITLE" \
          --arg type "issue" \
          --arg diffs "$DIFFS" \
          '{item:$item, title:$title, type:$type, changes:$diffs}')
        CHANGES=$(echo "$CHANGES" | jq --argjson c "$CHANGE" '. + [$c]')
        log "CHANGE: $item — $DIFFS"
      fi
    else
      log "NEW: Tracking $item (Issue: $TITLE)"
    fi
    
    NEW_STATE=$(echo "$NEW_STATE" | jq --arg k "$ITEM_KEY" --argjson v "$CURRENT" '.[$k] = $v')
  fi
done

# Save state
if [[ "$DRY_RUN" == "true" ]]; then
  log "DRY-RUN: Would save state to $STATE_FILE"
else
  echo "$NEW_STATE" > "$STATE_FILE"
fi

# Output
NUM_CHANGES=$(echo "$CHANGES" | jq 'length')

if [[ "$OUTPUT_FORMAT" == "json" ]]; then
  jq -n --argjson changes "$CHANGES" --arg count "$NUM_CHANGES" \
    '{status:"ok", changes_count:($count|tonumber), changes:$changes}'
else
  if [[ "$NUM_CHANGES" -gt 0 ]]; then
    echo "🔔 GitHub Watcher: $NUM_CHANGES change(s) detected"
    echo "$CHANGES" | jq -r '.[] | "  • \(.item) [\(.type)] \(.title): \(.changes)"'
  else
    echo "✅ GitHub Watcher: No changes detected"
  fi
fi

log "Run complete: $NUM_CHANGES changes"
