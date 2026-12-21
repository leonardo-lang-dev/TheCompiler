# `callable` + REST — called from outside the process

Three ordinary Leonardo functions, exposed over plain HTTP/1.1 + JSON to
a client that has never heard of Leonardo:

```
callable public fn add(a: Int, b: Int) -> Int
    add.rest_route(RestRoute("/add/{a}/{b}", "GET", "add", false))
    return a + b

callable public fn get_user(id: Int) -> Result(String)
    get_user.rest_route(RestRoute("/users/{id}", "GET", "get_user", false))
    ...

callable public fn greet(name: String, times: Option(Int), tags: Array(String)) -> Array(String)
    greet.rest_route(RestRoute("/greet", "POST", "greet", false))
    ...
```

That's the entire application-level API surface (`service.leo`) — no
server bootstrap module, no dispatch table, no manual JSON parsing.
`.rest_route(...)` declarations are compile-time data
(`docs/rest-callable-design.md` §2); `driver.rest_gateway`
(already bundled in every default driver package, `docs/driver-model.md`
§4) does the rest — the runtime process itself, launched with
`--enable-rest --rest-port=<port>`, IS the server.

This repo's own test suite (`runtime/demo_rest_gateway_e2e.sh`) already
exercises the same mechanism with `curl` as part of CI. This example is
the same idea, packaged as a standalone, runnable demo.

## What it demonstrates

- **`add`** — a plain `Int`-returning `callable` fn, with TWO path
  params (`{a}`/`{b}`) coerced from raw URL segments into the declared
  `Int` type.
- **`get_user`** — a `Result(String)`-shaped `callable` fn: the `Ok`
  path returns the real value as JSON; the `Err(RestError(status,
  message))` path (a lookup miss) maps to that EXACT HTTP status
  (`404`, not a generic fallback) — real per-error status control from
  day one (`docs/rest-callable-design.md` §7), not gRPC's original v1
  concession of one fixed code for every error.
- **`greet`** — a JSON *body* with a `String`, an `Option(Int)` (both
  present and absent, exercised separately), and an `Array(String)` —
  the full v1 parameter shape (§6) round-tripping over one call.

## Prerequisites

This repo built: `cargo build --release` (compiler) and `make -C
runtime` (SDK + runtime + default-driver zip, which already bundles
`driver.rest_gateway`) from the repo root. Nothing else — the calling
side is plain `curl`, already on virtually every machine.

## Run it

```bash
examples/rest_callable_demo/run_demo.sh
```

The script:

1. builds `service.leo` — the only file this example needs;
2. launches the runtime directly with `--enable-rest --rest-port=
   <port>` (no separate bootstrap step — see `service.leo`'s own header
   comment for why);
3. calls it with plain `curl`, asserting every response body/status;
4. tears everything down.

You can also just run the two commands from `run_demo.sh` yourself and
poke at it with `curl` interactively:

```bash
leonardo-c build examples/rest_callable_demo/service.leo -o /tmp/service.zip
runtime/leonardo /tmp/service.zip examples.rest_callable_demo.service --enable-rest --rest-port=8080 &

curl http://127.0.0.1:8080/add/2/3
curl http://127.0.0.1:8080/users/1
curl http://127.0.0.1:8080/users/99            # -> 404 {"error":"no user with id 99"}
curl -X POST -d '{"name":"world","tags":["a","b"]}' http://127.0.0.1:8080/greet
```

## Files

| File | Role |
|---|---|
| `service.leo` | The whole application — three `callable public fn`s, each with its own `.rest_route(...)` declaration. `run()` is a no-op; there is no bootstrap code to write. |
| `run_demo.sh` | Builds the service, launches it with `--enable-rest --rest-port=<port>`, and calls it with `curl`, asserting every result. |
