#!/bin/bash
# Refuses a release build that could not be rebuilt or that would not open cleanly on another Mac.
#   release-guard.sh     (`make release` runs it)
# 1. The repository has no uncommitted change: the build number is the commit count, and the tag must name what was built.
# 2. QUANTUM_SIGN_IDENTITY is a Developer ID Application identity: a published build is notarized.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail() { echo "release refused: $*" >&2; exit 1; }
[ -z "$(git -C "$ROOT" status --porcelain)" ] || fail "this repository has uncommitted changes"
case "${QUANTUM_SIGN_IDENTITY:-}" in
  "Developer ID Application: "*) ;;
  *) fail "set QUANTUM_SIGN_IDENTITY=\"Developer ID Application: NAME (TEAMID)\"" ;;
esac
echo "release guard: build $(git -C "$ROOT" rev-list --count HEAD), signature: $QUANTUM_SIGN_IDENTITY"
