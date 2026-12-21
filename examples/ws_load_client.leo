# examples/ws_load_client.leo — WebSocket load-test client, meant to be
# run as its own OS process against examples/ws_load_server.leo (see
# that file's own header comment for why "different node" means
# "different process on this host" in this sandboxed environment).
#
# Ramps up concurrent connections in batches (net.websocket_client.
# connect_ws — real handshake + a real text round-trip to prove the
# connection genuinely works, not just TCP-connected), watches each
# batch's failure rate, and stops ramping once failures cross
# FAILURE_THRESHOLD_PCT — that's the answer to "how many concurrent
# connections can it handle" for this environment. After the ramp
# stops it holds at that level (each connection sends a periodic
# keepalive text message, exercising the connection rather than just
# leaving it idle) for HOLD_DURATION_MS, then signals every worker to
# close and reports final counts.
#
# Every conn_worker is a `future fn` returning `()` — Leonardo's
# mandatory-`.await()` check (compiler/src/typeck.rs's E023) only
# applies to future fns with a non-`()` return type, so `()`-returning
# workers are legitimately fire-and-forget, exactly like examples/
# ws_echo_server.leo's own accept_loop -> handle_one dispatch. Results
# are reported via `global` counters instead of a return value — see
# ws_load_server.leo's own header comment for the same "not atomic,
# acceptable for a diagnostic counter" caveat, which applies here too.
#
# The realistic ceiling in a typical sandboxed container is the open-
# file-descriptor limit (`ulimit -n`, both soft AND hard capped low in
# some environments — check `ulimit -Hn` before assuming it can be
# raised), not anything WebSocket- or Leonardo-specific: every
# connection costs one fd on BOTH this process and the server process.
# MAX_TARGET here is set well above where that ceiling is expected to
# bite, so the natural failure-rate-triggered stop condition is what
# actually ends the ramp, not an artificial cap.
#
# Run it (after examples/ws_load_server.leo is already running):
#   leonardo-c run examples/ws_load_client.leo
module examples.ws_load_client

import net.websocket_client
import net.websocket
import core.bytes
import io.console
import os.time

const String: HOST = "127.0.0.1"
const Int:    PORT = 8095

const Int: BATCH_SIZE            = 50
const Int: BATCH_DELAY_MS        = 300
const Int: MAX_TARGET            = 6000
const Int: FAILURE_THRESHOLD_PCT = 20
const Int: HOLD_DURATION_MS      = 10000
const Int: KEEPALIVE_INTERVAL_MS = 4000

global Int:  g_attempted           = 0
global Int:  g_connected           = 0
global Int:  g_failed_connect      = 0
global Int:  g_failed_after_connect = 0
global Int:  g_active              = 0
global Bool: g_stop                = false

future fn conn_worker(id: Int) -> ()
    g_attempted = g_attempted + 1
    match net.websocket_client.connect_ws("ws://" + HOST + ":" + (PORT as String) + "/")
        Err(e: WsError) =>
            g_failed_connect = g_failed_connect + 1
            return ()
        Ok(client: WsClientConnection) =>
            g_connected = g_connected + 1
            g_active = g_active + 1
            match client.send_text("hello from load client " + (id as String))
                Err(e: WsError) =>
                    g_failed_after_connect = g_failed_after_connect + 1
                    g_active = g_active - 1
                    return ()
                Ok(_) => ()
            match client.recv_message()
                Err(e: WsError) =>
                    g_failed_after_connect = g_failed_after_connect + 1
                    g_active = g_active - 1
                    return ()
                Ok(maybe: Option(WsMessage)) =>
                    match maybe
                        None =>
                            g_failed_after_connect = g_failed_after_connect + 1
                            g_active = g_active - 1
                            return ()
                        Some(_) => ()

            Bool: alive = true
            loop
                match g_stop or (alive == false)
                    true => break
                    false => ()
                os.time.sleep_millis(KEEPALIVE_INTERVAL_MS)
                match g_stop
                    true => break
                    false =>
                        match client.send_text("keepalive")
                            Err(e: WsError) =>
                                alive = false
                            Ok(_) =>
                                match client.recv_message()
                                    Err(e: WsError) =>
                                        alive = false
                                    Ok(maybe2: Option(WsMessage)) =>
                                        match maybe2
                                            None =>
                                                alive = false
                                            Some(_) => ()

            client.close(1000, "")
            g_active = g_active - 1
    return ()

sync fn print_batch_report(batch_num: Int, batch_attempted: Int, batch_failed: Int) -> Int
    Int: failure_pct = 0
    match batch_attempted > 0
        true =>
            failure_pct = (batch_failed * 100) / batch_attempted
        false => ()
    io.console.println("[client] batch " + (batch_num as String) + ": attempted=" + (g_attempted as String) + " connected=" + (g_connected as String) + " active=" + (g_active as String) + " failed_connect=" + (g_failed_connect as String) + " failed_after=" + (g_failed_after_connect as String) + " batch_failure_pct=" + (failure_pct as String) + "%")
    return failure_pct

public fn run() -> Int
    io.console.println("ws load client -> ws://" + HOST + ":" + (PORT as String) + "/")
    io.console.println("ramping in batches of " + (BATCH_SIZE as String) + ", stopping if a batch's failure rate exceeds " + (FAILURE_THRESHOLD_PCT as String) + "%, target ceiling " + (MAX_TARGET as String))

    Int: batch_num = 0
    Int: stall_rounds = 0
    Bool: keep_ramping = true
    loop
        match keep_ramping
            false => break
            true => ()
        match g_attempted >= MAX_TARGET
            true =>
                io.console.println("[client] reached MAX_TARGET without hitting the failure threshold")
                keep_ramping = false
            false =>
                Int: before_attempted = g_attempted
                Int: before_failed = g_failed_connect + g_failed_after_connect
                Int: k = 0
                loop
                    match k >= BATCH_SIZE
                        true => break
                        false =>
                            Promise(()): w = conn_worker(before_attempted + k)
                            k = k + 1
                os.time.sleep_millis(BATCH_DELAY_MS)
                Int: batch_attempted = g_attempted - before_attempted
                Int: batch_failed = (g_failed_connect + g_failed_after_connect) - before_failed
                batch_num = batch_num + 1
                Int: failure_pct = print_batch_report(batch_num, batch_attempted, batch_failed)
                match failure_pct > FAILURE_THRESHOLD_PCT
                    true =>
                        io.console.println("[client] failure threshold exceeded -- stopping ramp (peak active so far: " + (g_active as String) + ")")
                        keep_ramping = false
                    false => ()
                # A batch that made literally zero new attempts means the
                # dispatch pipeline itself is saturated (LEO_POOL_MAX_WORKERS
                # on either side -- see this file's own header comment) --
                # distinct from an explicit connection failure, so it needs
                # its own stop condition or the ramp loop spins forever
                # (batch_attempted stays 0 -> failure_pct stays 0 -> the
                # threshold check above never fires).
                match batch_attempted == 0
                    true =>
                        stall_rounds = stall_rounds + 1
                    false =>
                        stall_rounds = 0
                match stall_rounds >= 3
                    true =>
                        io.console.println("[client] no new connections attempted for 3 consecutive rounds -- dispatch pipeline saturated, stopping ramp (active: " + (g_active as String) + ")")
                        keep_ramping = false
                    false => ()

    io.console.println("[client] ramp phase done. Holding for " + (HOLD_DURATION_MS as String) + "ms at active=" + (g_active as String) + "...")
    os.time.sleep_millis(HOLD_DURATION_MS)

    io.console.println("[client] FINAL: attempted=" + (g_attempted as String) + " connected=" + (g_connected as String) + " still_active=" + (g_active as String) + " failed_connect=" + (g_failed_connect as String) + " failed_after_connect=" + (g_failed_after_connect as String))

    g_stop = true
    io.console.println("[client] signaled stop, waiting for workers to close cleanly...")
    os.time.sleep_millis(3000)
    io.console.println("[client] done.")
    return 0
