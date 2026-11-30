#!/bin/bash
# Launches the editor demo in a given state, captures its window rectangle and stops ONLY the
# process it launched. Usage: scripts/editor-capture.sh <name> <state k=v,...> [file]
# Output: build/agents/step3/shots/<name>.png
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="$1"
STATE="$2"
FILE="${3:-Tests/Fixtures/complet.fountain}"
OUT="build/agents/step3/shots"
mkdir -p "$OUT"
BIN="$(swift build -c release --show-bin-path)/FountainStudioApp"
LOG="$OUT/$NAME.log"
"$BIN" --editor-demo "$FILE" --demo-state "$STATE" > "$LOG" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT
for _ in $(seq 1 100); do
    grep -q DEMO_READY "$LOG" && break
    sleep 0.2
done
RECT="$(grep DEMO_READY "$LOG" | sed -E 's/.*rect=//')"
sleep 1
screencapture -x -R"$RECT" "$OUT/$NAME.png"
echo "captured $OUT/$NAME.png rect=$RECT pid=$PID"
