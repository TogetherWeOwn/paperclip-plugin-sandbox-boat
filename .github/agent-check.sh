#!/usr/bin/env bash
# One offline named pre-PR check, the same locally (t3-route) and in .github/workflows/agent-check.yml.
# Excludes 5 handover tests requiring historical git objects (Boat push) and unsets Boat-injected ASCII_TOKEN/BOAT_ID for units.test.ts.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
case "${#}:${1:-}" in
  1:unit)
    npm ci --ignore-scripts --no-audit --no-fund
    npm run typecheck
    mapfile -d '' -t tests < <(find src -type f -name '*.test.ts' ! -path 'src/handover-journal.test.ts' ! -path 'src/handover-sources.test.ts' ! -path 'src/handover-state.test.ts' ! -path 'src/offload/handover-aliases.test.ts' ! -path 'src/offload/handover-clients.test.ts' -print0 | LC_ALL=C sort -z)
    (( ${#tests[@]} > 0 ))
    env -u ASCII_TOKEN -u BOAT_ID npx --no-install vitest run "${tests[@]}"
    npm run build
    ;;
  *)
    echo "usage: agent-check.sh unit" >&2
    exit 64
    ;;
esac
