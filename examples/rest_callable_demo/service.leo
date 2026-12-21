# examples/rest_callable_demo/service.leo — task #247: a `callable` fn
# demo genuinely REST-called from OUTSIDE the Leonardo process, over a
# real HTTP/1.1 socket, with plain `curl`. Unlike examples/grpc_callable_
# demo (which needs its own server.leo bootstrap module — driver.rpc_
# gateway.listen() is an ordinary app-called function), this file needs
# NO bootstrap module at all: `.rest_route(...)` declarations are
# compile-time data (docs/rest-callable-design.md §2), and driver.rest_
# gateway's activation is entirely runner-orchestrated (§4) — the
# runtime process is launched directly with --enable-rest --rest-port=
# <port>, and that's the whole "server". `run()` below only exists
# because `leonardo-c run`/the runtime need SOME entry point to call;
# it does nothing.
module examples.rest_callable_demo.service

import net.rest
import io.console

# GET /add/{a}/{b} — two path params, a bare (non-Result) Int return.
callable public fn add(a: Int, b: Int) -> Int
    add.rest_route(RestRoute("/add/{a}/{b}", "GET", "add", false))
    return a + b

# GET /users/{id} — a path param feeding a Result(T)-shaped return
# whose Err payload is `net.rest.RestError`: `Ok` maps to 200 + the real
# value, `Err(RestError(status, message))` maps to EXACTLY that HTTP
# status (task #242) — not gRPC's original v1 concession of one fixed
# code for every error.
fn lookup_user(id: Int) -> Option(String)
    match id
        1 => return Some("Ada Lovelace")
        2 => return Some("Alan Turing")
        _ => return None

callable public fn get_user(id: Int) -> Result(String)
    get_user.rest_route(RestRoute("/users/{id}", "GET", "get_user", false))
    match lookup_user(id)
        Some(name: String) => return Ok(name)
        None => return Err(RestError(net.rest.HTTP_NOT_FOUND, "no user with id " + (id as String)))

# POST /greet — a JSON body with a String, an Option(Int) (present vs.
# absent both handled), and an Array(String) — proves the full v1 param
# shape (docs/rest-callable-design.md §6) round-trips over one call.
#   curl -X POST -d '{"name":"world","tags":["a","b"]}' .../greet
#   curl -X POST -d '{"name":"world","times":3,"tags":["a","b"]}' .../greet
callable public fn greet(name: String, times: Option(Int), tags: Array(String)) -> Array(String)
    greet.rest_route(RestRoute("/greet", "POST", "greet", false))
    Int: n = 1
    match times
        Some(t: Int) =>
            n = t
        None => ()
    Array(String): out = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        out.append("Hello, " + name + "!")
        i = i + 1
    return out.concat(tags)

public sync fn run() -> Int
    io.console.println("examples.rest_callable_demo.service: nothing to run — see run_demo.sh")
    return 0
