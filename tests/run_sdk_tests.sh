#!/usr/bin/env bash
# Runs (not just type-checks) the SDK regression suite: every tests/sdk_*.leo
# file is actually JIT-executed via `leonardo-c run`, and its exit code (each
# file returns its own TestReport's `failed` count, so 0 == every assertion
# passed) is the pass/fail signal — unlike run_all.sh's `check`, which only
# proves the file compiles, never that its assertions hold at runtime.
set -uo pipefail

# shellcheck source=./check_stale_build.sh
source "$(dirname "$0")/check_stale_build.sh"

COMPILER="$(dirname "$0")/../target/debug/leonardo-c"

if [[ ! -f "$COMPILER" ]]; then
    echo "Compiler not found at $COMPILER — run 'cargo build' first."
    exit 1
fi

PASS=0
FAIL=0
ERRORS=()

for f in "$(dirname "$0")"/sdk_*.leo; do
    [[ -e "$f" ]] || continue
    out="$("$COMPILER" run "$f" 2>/tmp/sdk_test_stderr.$$)"
    rc=$?
    if [[ $rc -eq 0 ]]; then
        echo "PASS  $f  ($out)"
        PASS=$((PASS + 1))
    else
        echo "FAIL  $f  (exit $rc)"
        echo "$out" | sed 's/^/      /'
        tail -20 /tmp/sdk_test_stderr.$$ | sed 's/^/      stderr: /'
        FAIL=$((FAIL + 1))
        ERRORS+=("$f")
    fi
    rm -f /tmp/sdk_test_stderr.$$
done

echo ""
echo "Results: $PASS passed, $FAIL failed"

if [[ $FAIL -gt 0 ]]; then
    echo ""
    echo "Failed files:"
    for f in "${ERRORS[@]}"; do
        echo "  $f"
    done
    exit 1
fi
