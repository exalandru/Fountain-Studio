#!/bin/bash
# I5 in the full shell: opens FILE in the BUILT app, types in it at top / middle / end, prints the
# timings and stops ONLY the process it launched. Usage: scripts/shell-bench.sh [file] [keys]
set -euo pipefail
cd "$(dirname "$0")/.."
FILE="$(cd "$(dirname "${1:-Tests/Fixtures/generated-120pages.fountain}")" && pwd)/$(basename "${1:-Tests/Fixtures/generated-120pages.fountain}")"
KEYS="${2:-240}"
mkdir -p "$PWD/build/agents/step5/work"
# The app autosaves in place: always open a COPY, never a fixture.
cp "$FILE" "$PWD/build/agents/step5/work/$(basename "$FILE")"
FILE="$PWD/build/agents/step5/work/$(basename "$FILE")"
APP="${APP:-$PWD/dist/Fountain Studio.app}"
READY="$PWD/build/agents/step5/shell-bench.ready"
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
