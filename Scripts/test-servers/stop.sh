#!/usr/bin/env bash
# Stops the integration test servers started by start.sh (SIGTERM, then SIGKILL after 5 s). Idempotent.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PIDS="$ROOT/.testenv/pids"
[[ -d "$PIDS" ]] || { echo "nothing to stop"; exit 0; }
for f in "$PIDS"/*.pid; do
    [[ -e "$f" ]] || continue
    name="$(basename "$f" .pid)"; pid="$(cat "$f")"
    if kill -0 "$pid" 2>/dev/null; then
        kill "$pid" 2>/dev/null
        for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null
        echo "stopped $name (pid $pid)"
    else
        echo "$name not running"
    fi
    rm -f "$f"
done
