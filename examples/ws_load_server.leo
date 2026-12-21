# examples/ws_load_server.leo — WebSocket load-test server. Accepts an
# unbounded number of concurrent connections (net.websocket.accept()),
# echoes TEXT/BINARY messages, and prints periodic stats. Meant to be run
# as its own OS process (the "other node" — same host, separate process,
# talking over TCP loopback, matching every other client/server demo in
# this repo — this sandboxed environment has no second physical/virtual
# machine to run a real second node on) against examples/ws_load_client.leo.
#
# Every accepted connection dispatches its own `future fn handle_one`,
# same shape as examples/ws_echo_server.leo — which means every
# concurrent connection currently costs one real OS worker thread
# (runtime/scheduler.c's WORKER_STACK-backed pool, auto-growing on
# demand). That thread-per-connection cost, not anything WebSocket-
# specific, is expected to be the actual scaling ceiling this load test
# finds — see docs/status.md's own load-test section for the numbers.
#
# Stats counters below are plain `global` variables, not atomic — a
# concurrent `g_active = g_active + 1` from many worker threads at once
# is a genuine lost-update race (same caveat tests/sdk_tcp_chat_test.leo
# already documents for its own `global` accumulation). Acceptable here:
# this is a diagnostic/informational counter for a load-test tool, not a
# value anything correctness-critical depends on — under heavy
# concurrent load the printed numbers may undercount slightly, but the
# overall shape (does it plateau, does the failure rate spike) is what
# actually answers "how many connections can this handle".
#
# Run it:
#   leonardo-c run examples/ws_load_server.leo
# then, in a separate process/terminal:
#   leonardo-c run examples/ws_load_client.leo
module examples.ws_load_server

import net.tcp
import net.http_server
import net.websocket
import core.bytes
import io.console
import os.time

const Int: PORT = 8095

global Int: g_active          = 0
global Int: g_total_accepted  = 0
global Int: g_total_closed    = 0
global Int: g_total_errors    = 0
global Int: g_total_messages  = 0

future fn handle_one(conn: TcpConnection) -> ()
    g_active = g_active + 1
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) =>
            g_active = g_active - 1
            g_total_errors = g_total_errors + 1
            conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) =>
                    g_active = g_active - 1
                    g_total_errors = g_total_errors + 1
                Ok(ws: WsConnection) =>
                    loop
                        match ws.recv_message()
                            Err(e: WsError) => break
                            Ok(maybe_msg: Option(WsMessage)) =>
                                match maybe_msg
                                    None => break
                                    Some(msg: WsMessage) =>
                                        g_total_messages = g_total_messages + 1
                                        match msg.opcode == net.websocket.WS_OP_TEXT
                                            true => ws.send_text(core.bytes.to_string(msg.payload))
                                            false => ws.send_binary(msg.payload)
                    g_active = g_active - 1
                    g_total_closed = g_total_closed + 1
    return ()

future fn accept_loop(listener: TcpListener) -> ()
    loop
        match listener.accept()
            Ok(conn) =>
                g_total_accepted = g_total_accepted + 1
                Promise(()): handled = handle_one(conn)
            Err(e: NetError) =>
                g_total_errors = g_total_errors + 1
    return ()

future fn stats_printer() -> ()
    loop
        os.time.sleep_millis(2000)
        io.console.println("[server] active=" + (g_active as String) + " accepted=" + (g_total_accepted as String) + " closed=" + (g_total_closed as String) + " errors=" + (g_total_errors as String) + " messages=" + (g_total_messages as String))
    return ()

public fn run() -> Int
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (PORT as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("ws load server on ws://127.0.0.1:" + (PORT as String) + "/")
            Promise(()): sp = stats_printer()
            Promise(()): server = accept_loop(listener)
            Result(()): server_result = server.await()
            return 0
