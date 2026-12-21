# examples/trading_sim/main.leo — entry point for the trading-sim demo: a
# single order book (examples/trading_sim/book.leo) shared across every
# accepted connection, exposed both as a REST API (routes.yaml, dispatched
# via examples/trading_sim/api.leo, same net.rest pattern
# examples/rest_server.leo uses) and as a live WebSocket market-data feed
# on GET /ws/ticker.
#
# The order book lives as `global String` JSON blobs INSIDE
# examples/trading_sim/book.leo, never passed as a parameter to
# accept_loop/handle_one/ticker_loop below — every module that needs it
# calls book.leo's own module-level functions instead (`book.ticker_json
# ()`, ...). This isn't a style preference: every `future fn` call here
# (all three of these are `future fn`, since each handles one connection
# independently of the accept loop) deep-CLONES every pointer-typed
# argument it's given — `gen_future_call`'s own doc comment explains why:
# the spawned call outlives the caller's own frame, so it needs an
# independent copy, not an alias. Passing the order book through a
# `future fn` boundary as an `OrderBook` interface value would hand each
# connection's own handler a disconnected clone instead of the single
# shared book — this was tried first and failed exactly that way
# (confirmed via a real build error, `type 'OrderBook' has a field with
# no defined generic clone`, the moment `OrderBook` needed to prove
# itself clonable to cross a `future fn` boundary at all). Module-level
# state that function BODIES reference by name, never a value threaded
# through a call, is what sidesteps this — see book.leo's own header
# comment for the full three-constraint story (this one, the literal-
# only `static`/`global` initializer restriction, and why `static` itself
# had to be abandoned for `global`).
#
# `global` (see book.leo) fixed the outright CRASH an earlier `static`-
# based version of this file had under concurrent writers, but on its
# own still let concurrent order submissions silently lose each other's
# updates (a read-modify-write race, not a memory-safety issue) —
# precisely quantified with runtime/loadtest_trading_sim.py: ~60-99%
# loss across 8-64x concurrent writers, WORSE at higher concurrency
# (confirmed to persist, and even worsen, under `--cluster=enabled` too
# — cluster gossip replicates already-applied local writes to other
# nodes, it doesn't add same-node writer serialization, and the extra
# per-write Notify broadcast only widens the local race window; see
# docs/status.md for that experiment's own numbers). The actual fix —
# examples/trading_sim/engine.leo, wired in below — gives every book
# MUTATION exactly one caller: a small internal, loopback-only TCP
# service whose accept loop deliberately never wraps a connection in
# `Promise()`, so it only ever starts its next request after finishing
# the current one. `handle_one` below still runs fully concurrently
# across public connections (parsing, validation, JSON — all still
# parallel); only the final "touch the shared book" step, inside
# api.leo's submit/cancel handlers, is serialized through that one
# internal hop. See engine.leo's own header comment for the full design
# and why it needed no new language feature.
#
# Also matching net.websocket's own limitation (see that module's header
# comment and examples/chat_room_server.leo's): there is no server-
# initiated push from one connection's handler into another connection's
# own WsConnection. The ticker feed sidesteps this by never needing to —
# ticker_loop is a plain one-way feed: each WS client's own handler polls
# the shared order book on a timer and pushes straight to its OWN socket,
# never anyone else's.
module examples.trading_sim.main

import net.tcp
import net.http_server
import net.rest
import net.websocket
import core.json
import io.console
import os.process
import os.time
import examples.trading_sim.book as book
import examples.trading_sim.api as api
import examples.trading_sim.engine as engine

const Int:    DEFAULT_PORT       = 8090
const String: ROUTES_YAML        = "examples/trading_sim/routes.yaml"
const String: TICKER_PATH        = "/ws/ticker"
const Int:    TICKER_INTERVAL_MS = 500

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return fallback

# One-way market-data feed: no reads from the client at all, just a
# periodic snapshot push until the send itself fails (client gone).
future fn ticker_loop(ws: WsConnection) -> ()
    loop
        String: snapshot = book.ticker_json()
        match ws.send_text(snapshot)
            Ok(unit) => ()
            Err(e: WsError) => break
        os.time.sleep_millis(TICKER_INTERVAL_MS)
    return ()

future fn handle_one(conn: TcpConnection, routes: Array(CompiledRoute)) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) => conn.close()
        Ok(req: HttpRequest) =>
            String: decoded_path = net.http_server.percent_decode(req.path)
            match decoded_path == TICKER_PATH
                true =>
                    match net.websocket.accept(conn, req)
                        Err(e: WsError)      => ()
                        Ok(ws: WsConnection) => ticker_loop(ws)
                false =>
                    match net.rest.match_route(routes, decoded_path, req.method)
                        Some(m: MatchedRoute) =>
                            match net.rest.parse_body(req)
                                Ok(body: JsonValue) =>
                                    net.http_server.write_response(conn, net.rest.to_http_response(api.dispatch(m.handler_key, m.path_params, body)))
                                Err(e: JsonError) =>
                                    net.http_server.write_response(conn, net.rest.bad_request(e.message))
                        None =>
                            match net.rest.path_has_any_match(routes, decoded_path)
                                true  => net.http_server.write_response(conn, net.rest.method_not_allowed())
                                false => net.http_server.write_response(conn, net.rest.not_found_route())
    return ()

future fn accept_loop(listener: TcpListener, routes: Array(CompiledRoute)) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn, routes)
            Err(e) => ()
    return ()

public fn run() -> Int
    Int: port = env_int("PORT", DEFAULT_PORT)

    match net.tcp.listen(engine.engine_port())
        Err(e: NetError) =>
            io.console.eprintln("engine listen(" + (engine.engine_port() as String) + ") failed: " + e.message)
            return 1
        Ok(engine_listener) =>
            engine.launch(engine_listener)

            match net.rest.parse_routes_yaml(ROUTES_YAML)
                Err(e: RestConfigError) =>
                    io.console.eprintln("failed to load " + ROUTES_YAML + ": " + e.message)
                    return 1
                Ok(parsed: Array(RestRoute)) =>
                    # Compiled once here (a regex route's pattern), not per
                    # request: what net.rest.match_route takes.
                    match net.rest.compile_routes(parsed)
                        Err(e: RestConfigError) =>
                            io.console.eprintln("failed to compile " + ROUTES_YAML + ": " + e.message)
                            return 1
                        Ok(routes: Array(CompiledRoute)) =>
                            match net.tcp.listen(port)
                                Err(e: NetError) =>
                                    io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
                                    return 1
                                Ok(listener) =>
                                    io.console.println("trading-sim listening on 0.0.0.0:" + (port as String) + " (REST: " + (routes.len() as String) + " routes from " + ROUTES_YAML + ", WS ticker: " + TICKER_PATH + ", engine: 127.0.0.1:" + (engine.engine_port() as String) + ")")
                                    Promise(()): server = accept_loop(listener, routes)
                                    Result(()): server_result = server.await()
                                    return 0
