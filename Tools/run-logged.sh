#!/bin/bash
# Run one command from the repository root and keep its unfiltered output.
set -euo pipefail

if [[ $# -lt 2 || ( $1 != test && $1 != build ) ]]; then
    echo "Usage: bash Tools/run-logged.sh {test|build} command [args...]" >&2
    exit 64
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
mkdir -p .build-logs
log=$(mktemp ".build-logs/$1-$(date +%Y%m%d-%H%M%S)-$$.XXXXXX")
shift

run_with_build_log() {
    if command -v xcsift >/dev/null 2>&1; then
        "$@" 2>&1 | tee "$log" | xcsift -f toon -w
    else
        echo "xcsift が PATH に見つからないため、全ログをファイルに保存します。" >&2
        "$@" >"$log" 2>&1
    fi
}

if run_with_build_log "$@"; then
    run_status=0
else
    run_status=$?
fi
printf 'Exit code: %s\nFull log: %s\n' "$run_status" "$log"
exit "$run_status"
