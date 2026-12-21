# examples/http2_load_server.leo — HTTP/2 (h2c) load-test server. Accepts
# an unbounded number of concurrent TCP connections and speaks net.http2
# on each (net.http2.serve_tcp), answering GET / with a small text body
# and printing periodic stats. Meant to be run as its own OS process
# against examples/http2_load_client.leo (same "separate process on this
# host = separate node" convention as every other client/server demo in
# this repo — see ws_load_server.leo's own header comment).
#
# Every accepted connection dispatches its own `future fn handle_one`,
# same shape as examples/http2_server.leo — one real OS worker thread per
# concurrent connection (runtime/scheduler.c's auto-growing pool), not
# anything HTTP/2-specific. Expected finding, mirroring
# examples/ws_load_server.leo: the concurrent-CONNECTION ceiling should
# land in the same place the WebSocket load test found (LEO_POOL_MAX_WORKERS
# — see docs/status.md), since both are one-worker-per-persistent-
# connection workloads. What's new here that WebSocket couldn't exercise:
# net.http2's own single-connection throughput (many sequential
# request/response round trips over ONE held-open connection, each one
# going through the full HPACK decode + frame parse + handler + HPACK
# encode + frame pack + flow-control path).
#
# Stats counters are plain `global` variables — same "not atomic, fine
# for a diagnostic counter" caveat as ws_load_server.leo.
#
# Run it:
#   leonardo-c run examples/http2_load_server.leo
# then, in a separate process/terminal:
#   leonardo-c run examples/http2_load_client.leo
module examples.http2_load_server

import net.tcp
import net.http2
import net.http
import core.bytes
import io.console
import os.time

const Int: PORT = 8096

global Int: g_active         = 0
global Int: g_total_accepted = 0
global Int: g_total_closed   = 0
global Int: g_total_errors   = 0
global Int: g_total_requests = 0

fn route(req: Http2Request) -> Http2Response
    g_total_requests = g_total_requests + 1
    match req.path == "/echo"
        true =>
            return Http2Response(200, [HttpHeader("content-type", "text/plain")], req.body, [])
        false =>
            return Http2Response(200, [HttpHeader("content-type", "text/plain")], core.bytes.from_string("hello from http2 load server"), [])

future fn handle_one(conn: TcpConnection) -> ()
    g_active = g_active + 1
    Result(()): r = net.http2.serve_tcp(conn, route)
    match r
        Ok(_) => ()
        Err(_) =>
            g_total_errors = g_total_errors + 1
    conn.close()
    g_active = g_active - 1
    g_total_closed = g_total_closed + 1
    return ()

future fn accept_loop(listener: TcpListener) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                g_total_accepted = g_total_accepted + 1
                Promise(()): handled = handle_one(conn)
            Err(_) =>
                g_total_errors = g_total_errors + 1
    return ()

future fn stats_printer() -> ()
    loop
        os.time.sleep_millis(2000)
        io.console.println("[server] active=" + (g_active as String) + " accepted=" + (g_total_accepted as String) + " closed=" + (g_total_closed as String) + " errors=" + (g_total_errors as String) + " requests=" + (g_total_requests as String))
    return ()

public fn run() -> Int
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (PORT as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("http2 load server (h2c) on http://127.0.0.1:" + (PORT as String) + "/")
            Promise(()): sp = stats_printer()
            Promise(()): server = accept_loop(listener)
            Result(()): server_result = server.await()
            return 0
