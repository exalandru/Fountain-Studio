#!/bin/bash
# I5 in the full shell: opens FILE in the BUILT app, types in it at top / middle / end, prints the
# timings and stops ONLY the process it launched. Usage: scripts/shell-bench.sh [file] [keys]
# Env: APP=<built .app> (default dist/), BENCH_DIR=<scratch dir> (default build/agents/step5). A copy with its own bundle id
# (scripts/step10-capture.sh makes one) keeps the run off the owner's preferences.
set -euo pipefail
cd "$(dirname "$0")/.."
FILE="$(cd "$(dirname "${1:-Tests/Fixtures/generated-120pages.fountain}")" && pwd)/$(basename "${1:-Tests/Fixtures/generated-120pages.fountain}")"
KEYS="${2:-240}"
BENCH_DIR="${BENCH_DIR:-$PWD/build/agents/step5}"
mkdir -p "$BENCH_DIR/work"
# The app autosaves in place: always open a COPY, never a fixture.
cp "$FILE" "$BENCH_DIR/work/$(basename "$FILE")"
FILE="$BENCH_DIR/work/$(basename "$FILE")"
APP="${APP:-$PWD/dist/Fountain Studio.app}"
READY="$BENCH_DIR/shell-bench.ready"
rm -f "$READY"
open -n "$APP" --args -ApplePersistenceIgnoreState YES -AppleLanguages "(en)" --open "$FILE" --shell-state "bench=$KEYS" --ready-file "$READY"
PID=""
for _ in $(seq 1 100); do
    PID="$(pgrep -n -f "Contents/MacOS/FountainStudio.*--ready-file $READY" || true)"
    [ -n "$PID" ] && break
    sleep 0.1
done
[ -n "$PID" ] || { echo "app did not start" >&2; exit 1; }
trap 'kill "$PID" 2>/dev/null || true' EXIT
for _ in $(seq 1 600); do
    grep -q "analysis after the keys" "$READY" 2>/dev/null && break
    sleep 0.5
done
cat "$READY"
