#!/usr/bin/env python3
"""examples/grpc_callable_demo/client.py

A genuinely external gRPC client for examples/grpc_callable_demo/server.leo
-- plain Python 3 plus the standard `grpc` package, generated stubs, and
nothing Leonardo-specific at all. This is the whole point of the demo:
`server.leo` declares three ordinary `callable public fn`s
(docs/grpc-callable-design.md) and `driver.rpc_gateway` serves them over
real gRPC; this script proves that any standard gRPC client in any
language can call them, using only the `.proto` schema `leonardo-c proto`
emits (task #198) -- no Leonardo runtime, no Leonardo-specific tooling,
just the generic gRPC/Protobuf ecosystem.

Prerequisites (not installed by this script):
    pip install grpcio grpcio-tools

Usage: see run_demo.sh in this same directory, which generates the
Python stubs from grpc_callable_demo.proto, starts the server, and runs
this script against it. To run by hand instead:
    python3 -m grpc_tools.protoc -I. --python_out=. --grpc_python_out=. \\
        grpc_callable_demo.proto
    python3 client.py <port> <path-to-server.pem>
"""
import sys

import grpc

import grpc_callable_demo_pb2 as pb2
import grpc_callable_demo_pb2_grpc as pb2_grpc


def main() -> int:
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <port> <ca-cert-path>", file=sys.stderr)
        return 2
    port = sys.argv[1]
    ca_path = sys.argv[2]

    with open(ca_path, "rb") as f:
        root_certs = f.read()
    # driver.rpc_gateway negotiates real TLS+ALPN ("h2") -- an insecure
    # channel would never even get past the handshake. The demo's own
    # self-signed cert is used as `root_certificates` here purely because
    # it's self-signed (a real deployment would use a normal CA-issued
    # cert and skip this argument entirely, exactly like curl's own
    # --cacert for a self-signed server).
    creds = grpc.ssl_channel_credentials(root_certificates=root_certs)
    # 127.0.0.1, not "localhost" -- must match the cert's own
    # subjectAltName (see run_demo.sh's openssl invocation).
    channel = grpc.secure_channel(f"127.0.0.1:{port}", creds)
    stub = pb2_grpc.apiStub(channel)

    failures = 0
    checks = 0

    def check(desc: str, got, want) -> None:
        nonlocal failures, checks
        checks += 1
        if got == want:
            print(f"PASS  {desc}")
        else:
            print(f"FAIL  {desc} (got {got!r}, want {want!r})")
            failures += 1

    # ── Add: a plain Int-returning callable fn ──────────────────────────
    resp = stub.Add(pb2.AddRequest(a=7, b=35))
    check("Add(7, 35) == 42", resp.value, 42)

    # ── Divide: Result(Int) -> gRPC status mapping, Ok side ─────────────
    resp = stub.Divide(pb2.DivideRequest(a=84, b=2))
    check("Divide(84, 2) == 42 (Ok path)", resp.value, 42)

    # ── Divide: Result(Int) -> gRPC status mapping, Err side ────────────
    # A real gRPC client sees this as a raised RpcError, not a return
    # value -- exactly like any other gRPC service's error path, standard
    # ecosystem behavior, nothing Leonardo-specific about how it surfaces
    # here.
    try:
        stub.Divide(pb2.DivideRequest(a=1, b=0))
        checks += 1
        failures += 1
        print("FAIL  Divide(1, 0) raises grpc.RpcError (no exception was raised)")
    except grpc.RpcError as e:
        checks += 1
        print("PASS  Divide(1, 0) raises grpc.RpcError")
        # docs/grpc-callable-design.md §6 (task #208-213): `Divide`'s only
        # `return Err(...)` site directly constructs `DivideByZeroError`
        # (service.leo), which structurally has a `message: String` field
        # -- the compiler statically recognizes this and the gateway now
        # surfaces the REAL message text, not a fixed generic placeholder.
        # `DivideByZeroError` has no `code: Int` field, so the status
        # still falls back to the fixed UNKNOWN(2).
        check("Divide(1, 0) status code is UNKNOWN", e.code(), grpc.StatusCode.UNKNOWN)
        check(
            "Divide(1, 0) error message is the real DivideByZeroError.message text",
            e.details(),
            "cannot divide 1 by zero",
        )

    # ── Greet: a plain String-returning callable fn ─────────────────────
    resp = stub.Greet(pb2.GreetRequest(name="World"))
    check(
        "Greet(\"World\") returns the expected greeting",
        resp.value,
        "Hello, World! (this string was computed by a plain Leonardo fn, called over real gRPC)",
    )

    # ── Double: Array(Int) IN and Array(Int) OUT, both directions of the
    # Protobuf "repeated field" bridge in one real gRPC call (task
    # #214-219) ──────────────────────────────────────────────────────────
    resp = stub.Double(pb2.DoubleRequest(xs=[1, 2, 3, 4, 5]))
    check("Double([1, 2, 3, 4, 5]) == [2, 4, 6, 8, 10]", list(resp.value), [2, 4, 6, 8, 10])

    print()
    print(f"client.py: {checks - failures} passed, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
