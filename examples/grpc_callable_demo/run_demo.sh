#!/usr/bin/env bash
# examples/grpc_callable_demo/run_demo.sh — task #200: a `callable` fn
# demo genuinely gRPC-called from OUTSIDE the Leonardo process, not just
# from another Leonardo process (the existing test coverage --
# runtime/demo_rpc_gateway_transport.sh -- already proves the Leonardo-
# to-Leonardo path). Orchestrates:
#
#   1. build the server package (server.leo + service.leo + driver.
#      rpc_gateway.leo, --dep=runtime-drivers.zip -- same shape as
#      runtime/demo_rpc_gateway_transport.sh)
#   2. generate a self-signed TLS cert (same openssl invocation as that
#      script)
#   3. emit grpc_callable_demo.proto from service.leo (leonardo-c proto,
#      task #198) -- the ONLY Leonardo-specific step on the client side,
#      and even this is optional in principle: any hand-written .proto
#      matching the same schema would work identically, since this is
#      standard gRPC/Protobuf, not a Leonardo wire format
#   4. compile that .proto into real Python gRPC stubs via the STANDARD
#      `grpc_tools.protoc` (pip install grpcio grpcio-tools) -- no
#      Leonardo tooling involved from here on
#   5. start the server in the background
#   6. run client.py -- plain Python 3 + the standard `grpc` package --
#      against it
#   7. tear everything down
#
# Prerequisites: this repo built (cargo build, make -C runtime), and
# `pip install grpcio grpcio-tools` for the Python client side.
set -uo pipefail

EXAMPLE_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$EXAMPLE_DIR/../.."   # repo root -- leonardo-c's sdk.zip/runtime-drivers.zip
                          # lookup resolves relative to cwd (same convention
                          # every other runtime/demo_*.sh script already uses)
REPO_ROOT="$(pwd)"

PORT=50551
CERT_DIR="$(mktemp -d)"
WORK_DIR="$(mktemp -d)"

COMPILER="$REPO_ROOT/target/debug/leonardo-c"
[[ -x "$COMPILER" ]] || COMPILER="$REPO_ROOT/target/release/leonardo-c"
RUNTIME="$REPO_ROOT/runtime/leonardo"
[[ -x "$COMPILER" ]] || { echo "compiler not found -- run 'cargo build' from the repo root first"; exit 1; }
[[ -x "$RUNTIME"  ]] || { echo "runtime not found at $RUNTIME -- run 'make -C runtime' from the repo root first"; exit 1; }

if ! python3 -c "import grpc, grpc_tools" >/dev/null 2>&1; then
    echo "Python 'grpc'/'grpc_tools' packages not found -- run: pip install grpcio grpcio-tools"
    exit 1
fi

FAIL=0

clear_ports() { fuser -k "${PORT}/tcp" >/dev/null 2>&1; }
clear_ports

cleanup() {
    [[ -n "${SERVER_PID:-}" ]] && kill -TERM -- "-$SERVER_PID" 2>/dev/null
    sleep 0.3
    clear_ports
    rm -rf "$CERT_DIR" "$WORK_DIR"
}
trap cleanup EXIT

echo "=== [1/6] generating a self-signed TLS cert ==="
openssl genrsa -out "$CERT_DIR/server.key" 2048 >/dev/null 2>&1
openssl req -x509 -new -nodes -key "$CERT_DIR/server.key" -sha256 -days 1 \
    -subj "/O=leonardo-example/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" \
    -out "$CERT_DIR/server.pem" >/dev/null 2>&1

echo "=== [2/6] building the server package ==="
SERVER_ZIP="$WORK_DIR/server.zip"
if ! "$COMPILER" build \
        "$EXAMPLE_DIR/server.leo" "$EXAMPLE_DIR/service.leo" \
        runtime/default-driver-src/rpc_gateway.leo \
        --dep=runtime/default-driver/runtime-drivers.zip \
        -o "$SERVER_ZIP" > "$WORK_DIR/build.log" 2>&1; then
    echo "FAIL  building the server package"
    cat "$WORK_DIR/build.log"
    exit 1
fi

echo "=== [3/6] emitting grpc_callable_demo.proto from service.leo (leonardo-c proto) ==="
if ! "$COMPILER" proto "$EXAMPLE_DIR/service.leo" -o "$WORK_DIR/grpc_callable_demo.proto" 2> "$WORK_DIR/proto.log"; then
    echo "FAIL  emitting the .proto file"
    cat "$WORK_DIR/proto.log"
    exit 1
fi
cat "$WORK_DIR/proto.log"   # informational notes (if any) go to stderr

echo "=== [4/6] compiling the .proto into Python gRPC stubs (grpc_tools.protoc) ==="
if ! python3 -m grpc_tools.protoc -I"$WORK_DIR" --python_out="$WORK_DIR" --grpc_python_out="$WORK_DIR" \
        "$WORK_DIR/grpc_callable_demo.proto" > "$WORK_DIR/protoc.log" 2>&1; then
    echo "FAIL  compiling the .proto with grpc_tools.protoc"
    cat "$WORK_DIR/protoc.log"
    exit 1
fi

echo "=== [5/6] starting the server on :$PORT ==="
PORT=$PORT CERT_PATH="$CERT_DIR/server.pem" KEY_PATH="$CERT_DIR/server.key" \
    setsid "$RUNTIME" "$SERVER_ZIP" examples.grpc_callable_demo.server --enable-rpc \
    > "$WORK_DIR/server.log" 2>&1 &
SERVER_PID=$!
sleep 0.5   # give the TLS listener a moment to bind before the client connects

echo "=== [6/6] calling it from a plain Python 3 gRPC client (client.py) ==="
CLIENT_LOG="$WORK_DIR/client.log"
PYTHONPATH="$WORK_DIR" python3 "$EXAMPLE_DIR/client.py" "$PORT" "$CERT_DIR/server.pem" > "$CLIENT_LOG" 2>&1
CLIENT_EXIT=$?

echo
cat "$CLIENT_LOG"
echo

if [[ $CLIENT_EXIT -eq 0 ]]; then
    echo "PASS  client.py exited 0 (all assertions passed)"
else
    echo "FAIL  client.py exited 0 (all assertions passed) -- got exit code $CLIENT_EXIT"
    FAIL=1
fi

if [[ $FAIL -ne 0 ]]; then
    echo
    echo "=== server log ==="
    cat "$WORK_DIR/server.log"
fi

echo
if [[ $FAIL -eq 0 ]]; then
    echo "=== grpc_callable_demo: ALL CHECKS PASSED ==="
else
    echo "=== grpc_callable_demo: SOME CHECKS FAILED ==="
fi
exit $FAIL
