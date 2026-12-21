# examples/grpc_callable_demo/service.leo — the actual API surface: three
# plain `callable public fn`s, nothing else. Deliberately kept in its own
# module with NO imports of its own (not even `driver.rpc_gateway`) so
# `leonardo-c proto service.leo` (task #198) can emit a .proto for it
# directly, without needing `driver.rpc_gateway`'s own module to resolve
# first (that module lives outside the SDK search path -- see
# docs/driver-model.md §3 -- so a plain `leonardo-c proto`/`check` on a
# file that imports it fails to resolve on its own). `server.leo` (this
# same directory) is the actual bootstrap: it imports `driver.rpc_
# gateway` and calls `.listen()`, and is built together with THIS file
# into one package -- `listen()` scans the whole loaded package's own
# Symbol Table for `callable` entries, not just its own module, so these
# three functions get served with no `import examples.grpc_callable_demo.
# service` needed anywhere.
module examples.grpc_callable_demo.api

callable public fn Add(a: Int, b: Int) -> Int
    return a + b

# Result(T) -> gRPC status mapping (docs/driver-model.md §11.4): Ok(v)
# becomes gRPC status 0 with v as the real response body; Err(_) becomes
# gRPC status 2 (UNKNOWN) with a fixed message in the grpc-message
# trailer -- client.py checks both paths.
type DivideByZeroError(message: String)

callable public fn Divide(a: Int, b: Int) -> Result(Int)
    match b == 0
        true => return Err(DivideByZeroError("cannot divide " + (a as String) + " by zero"))
        false => return Ok(a / b)

callable public fn Greet(name: String) -> String
    return "Hello, " + name + "! (this string was computed by a plain Leonardo fn, called over real gRPC)"

# Array(T) in AND out (docs/grpc-callable-design.md §3.3, task #214-219):
# a `repeated sint64` field decoded into a real Array(Int), then a NEW
# Array(Int) built from it and encoded back out as its own `repeated`
# response field -- proves both directions of the Protobuf "repeated
# field" bridge over one real gRPC call, not just one side of it.
callable public fn Double(xs: Array(Int)) -> Array(Int)
    Array(Int): out = []
    Int: i = 0
    loop
        match i >= xs.len()
            true => break
            false => ()
        out.append(xs.get(i) * 2)
        i = i + 1
    return out
