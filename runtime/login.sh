#!/bin/bash
# Triggered by the widget's sign-in button (WatchPaths on the login trigger file):
# opens the claude.ai sign-in window, then refreshes Claude usage.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
DIR="$(cd "$(dirname "$0")" && pwd)"
HELPER="$HOME/Library/Application Support/AIUsage/ClaudeUsageHelper.app/Contents/MacOS/ClaudeUsageHelper"
# The trigger names what to sign in to: "console" (API credit) or anything else (claude.ai).
case "$(cat "$HOME/Library/Caches/ai_usage_login.trigger" 2>/dev/null)" in
  console*) MODE=login-console ;;
  *) MODE=login ;;
esac
[ -x "$HELPER" ] && "$HELPER" "$MODE"
bash "$DIR/fetch_one.sh" claude
