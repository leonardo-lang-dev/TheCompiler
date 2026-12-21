#!/usr/bin/env bash
# examples/rest_callable_demo/run_demo.sh — task #247: a `callable` fn
# demo genuinely REST-called from OUTSIDE the Leonardo process, with
# plain `curl` over a real HTTP/1.1 socket. Unlike examples/grpc_
# callable_demo/run_demo.sh, there is no server bootstrap module to
# build, no TLS cert to generate, and no client stub generation step:
# `.rest_route(...)` declarations are compile-time data (docs/rest-
# callable-design.md §2) and driver.rest_gateway's activation is
# entirely runner-orchestrated (§4) — the runtime process IS the
# server, launched directly with --enable-rest --rest-port=<port>.
#
#   1. build service.leo (the ONLY file — driver.rest_gateway is already
#      bundled in runtime/default-driver/runtime-drivers.zip, task #243)
#   2. launch it with --enable-rest --rest-port=<port>
#   3. call it with plain curl: path params, JSON body params (Option
#      present/absent, Array), and a RestError -> real HTTP status
#   4. tear everything down
set -uo pipefail

EXAMPLE_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$EXAMPLE_DIR/../.."   # repo root -- leonardo-c's sdk.zip/runtime-drivers.zip
                          # lookup resolves relative to cwd (same convention
                          # every other runtime/demo_*.sh script already uses)
REPO_ROOT="$(pwd)"

PORT=58611

COMPILER="$REPO_ROOT/target/release/leonardo-c"
[[ -x "$COMPILER" ]] || COMPILER="$REPO_ROOT/target/debug/leonardo-c"
RUNTIME="$REPO_ROOT/runtime/leonardo"
[[ -x "$COMPILER" ]] || { echo "compiler not found — run 'cargo build --release' from the repo root first"; exit 1; }
[[ -x "$RUNTIME"  ]] || { echo "runtime not found at $RUNTIME — run 'make -C runtime' from the repo root first"; exit 1; }

FAIL=0
check() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$actual" == "$expected" ]]; then
        echo "PASS  $desc"
    else
        echo "FAIL  $desc (expected [$expected], got [$actual])"
        FAIL=1
    fi
}

clear_ports() { fuser -k "${PORT}/tcp" >/dev/null 2>&1; }
clear_ports

WORK_DIR="$(mktemp -d)"
cleanup() {
    [[ -n "${SERVER_PID:-}" ]] && kill -TERM -- "-$SERVER_PID" 2>/dev/null
    sleep 0.3
    clear_ports
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "=== [1/3] building the service ==="
SERVER_ZIP="$WORK_DIR/service.zip"
if ! "$COMPILER" build "$EXAMPLE_DIR/service.leo" -o "$SERVER_ZIP" > "$WORK_DIR/build.log" 2>&1; then
    echo "FAIL  building the service"
    cat "$WORK_DIR/build.log"
    exit 1
fi

echo "=== [2/3] launching with --enable-rest --rest-port=$PORT ==="
setsid "$RUNTIME" "$SERVER_ZIP" examples.rest_callable_demo.service --enable-rest --rest-port="$PORT" \
    > "$WORK_DIR/server.log" 2>&1 &
SERVER_PID=$!

for i in $(seq 1 50); do
    grep -q "driver.rest_gateway listening on" "$WORK_DIR/server.log" 2>/dev/null && break
    sleep 0.1
done
if ! grep -q "driver.rest_gateway listening on" "$WORK_DIR/server.log" 2>/dev/null; then
    echo "FAIL  server never logged 'listening' within 5s"
    cat "$WORK_DIR/server.log"
    exit 1
fi

echo "=== [3/3] calling it with plain curl ==="
BASE="http://127.0.0.1:$PORT"

echo "  curl $BASE/add/2/3"
check "GET /add/{a}/{b}" "5" "$(curl -s -m 3 "$BASE/add/2/3")"

echo "  curl $BASE/users/1"
check "GET /users/1 (Ok)" '"Ada Lovelace"' "$(curl -s -m 3 "$BASE/users/1")"

echo "  curl $BASE/users/99 (expect 404 via net.rest.RestError)"
CODE99="$(curl -s -m 3 -o "$WORK_DIR/resp99.json" -w '%{http_code}' "$BASE/users/99")"
check "GET /users/99 status" "404" "$CODE99"
check "GET /users/99 body" '{"error":"no user with id 99"}' "$(cat "$WORK_DIR/resp99.json")"

echo "  curl -X POST -d '{\"name\":\"world\",\"tags\":[\"a\",\"b\"]}' $BASE/greet"
check "POST /greet (Option(Int) absent)" \
    '["Hello, world!","a","b"]' \
    "$(curl -s -m 3 -X POST -d '{"name":"world","tags":["a","b"]}' "$BASE/greet")"

echo "  curl -X POST -d '{\"name\":\"world\",\"times\":2,\"tags\":[\"a\"]}' $BASE/greet"
check "POST /greet (Option(Int) present)" \
    '["Hello, world!","Hello, world!","a"]' \
    "$(curl -s -m 3 -X POST -d '{"name":"world","times":2,"tags":["a"]}' "$BASE/greet")"

echo
if [[ $FAIL -eq 0 ]]; then
    echo "=== rest_callable_demo: ALL CHECKS PASSED ==="
else
    echo "=== rest_callable_demo: SOME CHECKS FAILED ==="
    echo "--- server log ---"
    cat "$WORK_DIR/server.log"
fi
exit $FAIL
