#!/bin/bash
# Runs `swift test` with a wall-clock limit and a memory ceiling, and on either limit kills the
# WHOLE process group — `swift test` and every `swiftpm-testing-helper` it spawned.
#
# Why: `timeout N swift test` (or `swift test &`) only signals the `swift test` process. Its test
# helper is re-parented to launchd and keeps running; a test stuck in an allocating loop then grows
# without bound. Four such orphans reached 88–271 GB and froze the machine (WindowServer watchdog).
#
# Usage: scripts/swift-test-guarded.sh [swift test args…]
# Env:   TEST_TIMEOUT_S (default 600), TEST_MEM_LIMIT_GB (default 8, summed over the group).
set -u
timeout_s="${TEST_TIMEOUT_S:-600}"
limit_kb=$(( ${TEST_MEM_LIMIT_GB:-8} * 1024 * 1024 ))

set -m                       # job control: the background job gets its own process group
swift test "$@" &
pgid=$!
set +m

kill_group() {
    echo "swift-test-guarded: $1 — killing process group $pgid" >&2
    kill -TERM -- "-$pgid" 2>/dev/null
    sleep 2
    kill -KILL -- "-$pgid" 2>/dev/null
}
trap 'kill_group "interrupted"; exit 130' INT TERM

start=$SECONDS
while kill -0 "$pgid" 2>/dev/null; do
    rss_kb=$(ps -A -o pgid=,rss= | awk -v g="$pgid" '$1 == g { s += $2 } END { print s + 0 }')
    if (( rss_kb > limit_kb )); then
        kill_group "memory $(( rss_kb / 1024 )) MB over the ${TEST_MEM_LIMIT_GB:-8} GB ceiling"
        wait "$pgid" 2>/dev/null; exit 137
    fi
    if (( SECONDS - start > timeout_s )); then
        kill_group "timeout after ${timeout_s}s"
        wait "$pgid" 2>/dev/null; exit 124
    fi
    sleep 1
done
wait "$pgid"
