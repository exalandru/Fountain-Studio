#!/bin/bash
# Launches the BUILT app (dist/Fountain Studio.app) through LaunchServices (so it becomes the active app
# and its window draws as key) on a file in a given shell state, captures the window with screencapture
# and stops ONLY the process it launched (found by its unique --ready-file argument).
# CAPTURE_EXTRA_ARGS="-AppleShowScrollBars Always": extra app arguments (legacy scrollers for the layout checks).
# Usage: scripts/shell-capture.sh <name> <state k=v,...> [file]
# Output: build/agents/step5/shots/<name>.png (+ .ready)
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="$1"
STATE="$2"
FILE="$(cd "$(dirname "${3:-Tests/Fixtures/complet.fountain}")" && pwd)/$(basename "${3:-Tests/Fixtures/complet.fountain}")"
OUT="${CAPTURE_DIR:-$PWD/build/agents/step5/shots}"
mkdir -p "$OUT" "$PWD/build/agents/step5/work"
# The app autosaves in place: always open a COPY, never a fixture.
cp "$FILE" "$PWD/build/agents/step5/work/$(basename "$FILE")"
FILE="$PWD/build/agents/step5/work/$(basename "$FILE")"
# CAPTURE_COMPANIONS=<folder>: a companion folder to copy beside the copy (replacing any left by an earlier run).
if [ -n "${CAPTURE_COMPANIONS:-}" ]; then
    DEST="${FILE%.fountain}.fountainstudio"
    rm -rf "$DEST"
    cp -R "$CAPTURE_COMPANIONS" "$DEST"
fi
APP="${APP:-$PWD/dist/Fountain Studio.app}"
READY="$OUT/$NAME.ready"
rm -f "$READY"
# AppKit reads the command line as `-key value` pairs and opens a word left over as a document. So the system's
# pairs come first and every one of our flags is a single word, `--flag=value`.
open -n "$APP" --args -ApplePersistenceIgnoreState YES -AppleLanguages "(en)" -AppleLocale en_US ${CAPTURE_EXTRA_ARGS:-} \
    "--open=$FILE" "--shell-state=$STATE" "--ready-file=$READY"
PID=""
for _ in $(seq 1 100); do
    PID="$(pgrep -n -f "Contents/MacOS/FountainStudio.*--ready-file=$READY" || true)"
    [ -n "$PID" ] && break
    sleep 0.1
done
[ -n "$PID" ] || { echo "app did not start" >&2; exit 1; }
# Stops the process this run started and waits for it to be gone.
stop() {
    kill "$PID" 2>/dev/null || return 0
    for _ in $(seq 1 30); do kill -0 "$PID" 2>/dev/null || return 0; sleep 0.1; done
    kill -9 "$PID" 2>/dev/null || true
}
trap stop EXIT
for _ in $(seq 1 100); do
    [ -s "$READY" ] && break
    sleep 0.2
done
[ -s "$READY" ] || { echo "no window reported; do not retry, read the command line: $(ps -o args= -p "$PID")" >&2; exit 1; }
WID="$(sed -E 's/.*window=([0-9]+).*/\1/' "$READY")"
sleep 1
if [ -n "${CAPTURE_REGION:-}" ]; then
    # Child windows (the completion popup) are not part of `-l <window>`: capture the screen rectangle instead.
    FRAME="$(sed -E 's/.*frame=([0-9,-]+).*/\1/' "$READY")"
    screencapture -x -R"$FRAME" "$OUT/$NAME.png"
else
    screencapture -x -o -l"$WID" "$OUT/$NAME.png"
fi
echo "captured $OUT/$NAME.png window=$WID pid=$PID"
