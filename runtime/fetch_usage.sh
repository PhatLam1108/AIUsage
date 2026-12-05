#!/bin/bash
# Refresh ALL providers in parallel (used by LaunchAgent background refresh).
# Each provider writes its own result into the shared cache as soon as it finishes.
# Sources switched off in the Accounts window return immediately (fetch_one.sh checks config.json).
DIR="$(cd "$(dirname "$0")" && pwd)"
ONE="$DIR/fetch_one.sh"

bash "$ONE" claude &
bash "$ONE" codex &
bash "$ONE" agy &
bash "$ONE" gemini &
bash "$ONE" codexhist &
bash "$ONE" insights &
# Websites and servers for the Cast "Web and servers" screen (does nothing without servers.json).
python3 "$DIR/servers.py" >/dev/null 2>&1 &
wait

cat "$HOME/.ai_usage_cache.json" 2>/dev/null

# The installer records where the app lives (it may not be in /Applications).
APP_PATH="$(python3 -c 'import json,os,sys; print(json.load(open(sys.argv[1])).get("app_path",""))' \
            "$HOME/Library/Application Support/AIUsage/config.json" 2>/dev/null)"
APP="${APP_PATH:-/Applications/AIUsage.app}/Contents/MacOS/AIUsage"

# Keep the Cast display (Nest Hub) up to date on every run, app open or not: when casting is
# on, the app joins the AIUsage session already on the display, sends the new numbers and quits.
# It never launches anything there. Not backgrounded: under the trigger LaunchAgent, launchd
# kills whatever is left in the job's process group the moment this script exits.
if [ "$(defaults read com.stevenlam.AIUsage castEnabled 2>/dev/null)" = "1" ]; then
  [ -x "$APP" ] && "$APP" --cast-push >/dev/null 2>&1
fi
