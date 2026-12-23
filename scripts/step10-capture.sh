#!/bin/bash
# Captures a window of a COPY of the built app that has its own bundle id (com.exalandru.fountainstudio.capture):
# preferences changed by a capture never touch the owner's defaults (same app id as the installed build).
# Stops ONLY the process it launched (found by its unique --ready-file argument).
# Usage: scripts/step10-capture.sh <name> <lang en|fr> <app args...>
#   e.g. scripts/step10-capture.sh settings-general en --open-settings=general
#        scripts/step10-capture.sh fr-script fr --open <copy.fountain> --shell-state tab=assistant
# Env: APP_SRC (app to copy; default build/agents/step10/dist), WORK_SUFFIX (separate copy per source), CAPTURE_DIR (default build/agents/step10/shots), CAPTURE_DEFAULTS="k=v ..." (extra -key value args, e.g. display.paper white).
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="$1"; LANG_="$2"; shift 2
OUT="${CAPTURE_DIR:-$PWD/build/agents/step10/shots}"
WORK="$PWD/build/agents/step10/work${WORK_SUFFIX:-}"
SRC="${APP_SRC:-$PWD/build/agents/step10/dist/Fountain Studio.app}"
mkdir -p "$OUT" "$WORK"
APP="$WORK/Fountain Studio.app"
if [ ! -d "$APP" ] || [ "$SRC/Contents/MacOS/FountainStudio" -nt "$APP/Contents/MacOS/FountainStudio" ]; then
    rm -rf "$APP"
    cp -R "$SRC" "$APP"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.exalandru.fountainstudio.capture" "$APP/Contents/Info.plist"
    codesign --force --deep -s - "$APP"
fi
READY="$OUT/$NAME.ready"
# AppKit reads the command line as `-key value` pairs and opens a word left over as a document. So the system's
# pairs come first and every one of our flags is a single word, `--flag=value`.
ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
    --open | --shell-state | --open-settings | --demo-state) ARGS+=("$1=$2"); shift 2 ;;
    -[!-]*) echo "pass extra -key value pairs in CAPTURE_EXTRA_ARGS: $1" >&2; exit 2 ;;
    *) ARGS+=("$1"); shift ;;
    esac
done
rm -f "$READY"
case "$LANG_" in fr) LOCALE=fr_FR ;; *) LOCALE=en_US ;; esac
open -n "$APP" --args -ApplePersistenceIgnoreState YES -AppleLanguages "($LANG_)" -AppleLocale "$LOCALE" ${CAPTURE_EXTRA_ARGS:-} \
    "${ARGS[@]}" "--ready-file=$READY"
PID=""
for _ in $(seq 1 100); do
    PID="$(pgrep -n -f "Contents/MacOS/FountainStudio.*--ready-file=$READY" || true)"
    [ -n "$PID" ] && break
    sleep 0.1
done
[ -n "$PID" ] || { echo "app did not start" >&2; exit 1; }
echo "pid=$PID" > "$OUT/$NAME.pid"
# Stops the process this run started and waits for it to be gone.
stop() {
    kill "$PID" 2>/dev/null || return 0
    for _ in $(seq 1 30); do kill -0 "$PID" 2>/dev/null || return 0; sleep 0.1; done
    kill -9 "$PID" 2>/dev/null || true
}
trap stop EXIT
for _ in $(seq 1 ${READY_TRIES:-100}); do [ -s "$READY" ] && break; sleep 0.2; done
[ -s "$READY" ] || { echo "no window reported; do not retry, read the command line: $(ps -o args= -p "$PID")" >&2; exit 1; }
WID="$(sed -E 's/.*window=([0-9]+).*/\1/' "$READY")"
# CAPTURE_ACTIVATE=1: bring the running copy to the front (with Stage Manager a background window is captured tilted).
[ -z "${CAPTURE_ACTIVATE:-}" ] || open "$APP"
sleep 1
screencapture -x -o -l"$WID" "$OUT/$NAME.png"
echo "captured $OUT/$NAME.png window=$WID pid=$PID"
