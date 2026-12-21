# `callable` + gRPC — called from outside the process

Three ordinary Leonardo functions, exposed over real gRPC to a client
that has never heard of Leonardo:

```
callable public fn Add(a: Int, b: Int) -> Int
    return a + b

callable public fn Divide(a: Int, b: Int) -> Result(Int)
    ...

callable public fn Greet(name: String) -> String
    return "Hello, " + name + "!"
```

That's the entire application-level API surface (`service.leo`). No
`.proto` written by hand, no service registration call, no manual
(de)serialization — the `callable` keyword and `driver.rpc_gateway`
(`docs/grpc-callable-design.md`, `docs/driver-model.md` §11) do the
rest.

This repo's own test suite (`runtime/demo_rpc_gateway_transport.sh`)
already proves the feature works Leonardo-to-Leonardo — a separate
Leonardo process acting as the client. This example proves the other
half: `client.py`, plain Python 3 plus the standard `grpc` package, is
a genuinely external client with **zero Leonardo-specific tooling** on
the calling side.

## What it demonstrates

- **`Add`** — a plain `Int`-returning `callable` fn, called with real
  Protobuf-encoded arguments over HTTP/2.
- **`Divide`** — a `Result(Int)`-returning `callable` fn: the Ok path
  (`Divide(84, 2)`) returns a real value; the Err path (`Divide(1, 0)`)
  surfaces to the Python client as an ordinary `grpc.RpcError` with
  status `UNKNOWN` — exactly how any other gRPC service's errors would
  reach a Python caller, nothing Leonardo-specific about the client-side
  handling.
- **`Greet`** — a `String`-returning `callable` fn, exercising
  Protobuf's length-delimited wire type end to end.
- **`.proto` emission** (`leonardo-c proto`, task #198) — the ONE
  Leonardo-specific step in the whole pipeline, and even that is only a
  convenience: any hand-written `.proto` describing the same three RPCs
  would work identically, since the wire format is standard gRPC/
  Protobuf, not something Leonardo invented.

## Prerequisites

- This repo built: `cargo build` (compiler) and `make -C runtime` (SDK +
  runtime + default-driver zip) from the repo root.
- Python 3 with the standard gRPC packages: `pip install grpcio
  grpcio-tools` (these generate and run the client — nothing else in
  this example needs them).

## Run it

```bash
examples/grpc_callable_demo/run_demo.sh
```

The script:

1. builds `server.leo` + `service.leo` (together with `driver.
   rpc_gateway.leo`, since driver default implementations live outside
   the SDK search path — see `docs/driver-model.md` §3) into one
   package;
2. generates a self-signed TLS cert (`driver.rpc_gateway.listen()`
   always negotiates real TLS+ALPN, never plaintext);
3. runs `leonardo-c proto service.leo` to emit
   `grpc_callable_demo.proto`;
4. compiles that `.proto` into real Python gRPC stubs via the standard
   `grpc_tools.protoc` — no Leonardo tooling involved from this point
   on;
5. starts the server in the background;
6. runs `client.py` — plain Python, the generated stubs, and the
   standard `grpc` package — against it, asserting every result;
7. tears everything down.

`client.py` can also be run by hand against a server started separately
(see its own docstring) — the `run_demo.sh` orchestration exists purely
to make the whole pipeline reproducible in one command, not because any
of these steps depend on each other in a Leonardo-specific way.

## Files

| File | Role |
|---|---|
| `service.leo` | The API surface — three `callable public fn`s, no imports of its own (kept import-free specifically so `leonardo-c proto` can target it directly). |
| `server.leo` | The bootstrap — imports `driver.rpc_gateway`, binds a TLS listener, blocks serving requests. Owns no application logic; `listen()` enumerates `callable` entries across the whole loaded package, not just this module. |
| `client.py` | A genuinely external gRPC client — plain Python 3 + the standard `grpc` package + generated stubs. |
| `run_demo.sh` | Orchestrates the full pipeline end to end. |
