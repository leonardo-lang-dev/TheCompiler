# sdk_net_serve_test.leo — end-to-end coverage for net.tcp.serve()'s
# stream-based signature (docs/driver-model.md §7's driver.network, the
# default reactor-backed implementation in runtime/default-driver-src/
# network.leo): proves the whole chain works together, not just each
# layer in isolation — net.tcp.leo resolves "driver.network.serve_stream"
# via the Symbol Table (runtime/scheduler.c's
# leo_network_driver_serve_stream), the default driver registers the
# listener with the epoll accept reactor's stream-dispatch mode (runtime/
# io_reactor.c), and each accepted connection's raw handle is pushed
# directly into the Stream(Int) the reactor's C code never had to resolve
# a name for — no worker-pool involvement at all for the accept step
# itself.
#
# `handler` (below, `accept_loop`) is invoked exactly ONCE — not once per
# connection — and runs on its own dedicated thread for the listener's
# whole lifetime (leo_stream_spawn_producer, never a future-fn worker).
# Concurrency across connections is now the handler's own explicit
# choice, not automatic: `handle_one` is declared `future fn` so each
# accepted connection still gets its own worker, preserving this test's
# original concurrency proof (N connections, deliberately exceeding a
# typical dev machine's core count, all served correctly at once).
#
# `TcpConnection` now has `private construct` (closes the cross-node-
# scheduling hazard a bare Int-handle interface used to expose) — this
# test module, being outside net.tcp, reconstructs one from the stream's
# raw Int via the sanctioned `net.tcp.wrap_connection_handle()` escape
# hatch, then only ever touches it through the `sync .with()` wrapper.
module tests.sdk_net_serve_test

import net.tcp
import core.testing

const Int: PORT = 59779
const Int: N = 8

public future fn handle_one(h: Int) -> ()
    net.tcp.wrap_connection_handle(h).with(fn(conn: TcpConnection) ->
        Array(Byte): req = conn.recv_bytes(64)
        conn.send_bytes(req)
        conn.close()
        return ()
    )
    return ()

# The serve() handler itself — invoked once, reads the accept-stream for
# the listener's entire lifetime. Dispatches each connection to its own
# future fn worker rather than processing inline, so N clients are
# genuinely served concurrently, not one at a time.
fn accept_loop(conns: Stream(Int)) -> ()
    Cursor(Int): cur = conns.subscribe()
    loop
        match cur.read()
            Some(h: Int) => handle_one(h)
            None => break
    return ()

future fn fetch_echo(port: Int, b: Int) -> Array(Byte)
    Array(Byte): payload = [b as Byte]
    match net.tcp.connect("127.0.0.1", port)
        Ok(conn) =>
            conn.send_bytes(payload)
            Array(Byte): resp = conn.recv_bytes(64)
            conn.close()
            return resp
        Err(_) =>
            return []

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen succeeded", false)
        Ok(listener) =>
            match listener.serve(accept_loop)
                Err(e: NetError) =>
                    t.assert_true("serve() registered: " + e.message, false)
                Ok(_) =>
                    t.assert_true("serve() registered", true)

                    # N concurrent client fetches, all Promises created
                    # before any await — no accept loop worker in the mix
                    # to contend with them (the accept-stream reader lives
                    # on its own dedicated thread, never the worker pool).
                    Promise(Array(Byte)): p1 = fetch_echo(PORT, 1)
                    Promise(Array(Byte)): p2 = fetch_echo(PORT, 2)
                    Promise(Array(Byte)): p3 = fetch_echo(PORT, 3)
                    Promise(Array(Byte)): p4 = fetch_echo(PORT, 4)
                    Promise(Array(Byte)): p5 = fetch_echo(PORT, 5)
                    Promise(Array(Byte)): p6 = fetch_echo(PORT, 6)
                    Promise(Array(Byte)): p7 = fetch_echo(PORT, 7)
                    Promise(Array(Byte)): p8 = fetch_echo(PORT, 8)

                    Result(Array(Byte)): r1 = p1.await()
                    Result(Array(Byte)): r2 = p2.await()
                    Result(Array(Byte)): r3 = p3.await()
                    Result(Array(Byte)): r4 = p4.await()
                    Result(Array(Byte)): r5 = p5.await()
                    Result(Array(Byte)): r6 = p6.await()
                    Result(Array(Byte)): r7 = p7.await()
                    Result(Array(Byte)): r8 = p8.await()

                    match r1
                        Ok(v: Array(Byte)) =>
                            Byte: b1 = v.get(0)
                            t.assert_eq_int("echo 1 byte", b1 as Int, 1)
                        Err(_) =>
                            t.assert_true("echo 1 future did not error", false)
                    match r2
                        Ok(v: Array(Byte)) =>
                            Byte: b2 = v.get(0)
                            t.assert_eq_int("echo 2 byte", b2 as Int, 2)
                        Err(_) =>
                            t.assert_true("echo 2 future did not error", false)
                    match r3
                        Ok(v: Array(Byte)) =>
                            Byte: b3 = v.get(0)
                            t.assert_eq_int("echo 3 byte", b3 as Int, 3)
                        Err(_) =>
                            t.assert_true("echo 3 future did not error", false)
                    match r4
                        Ok(v: Array(Byte)) =>
                            Byte: b4 = v.get(0)
                            t.assert_eq_int("echo 4 byte", b4 as Int, 4)
                        Err(_) =>
                            t.assert_true("echo 4 future did not error", false)
                    match r5
                        Ok(v: Array(Byte)) =>
                            Byte: b5 = v.get(0)
                            t.assert_eq_int("echo 5 byte", b5 as Int, 5)
                        Err(_) =>
                            t.assert_true("echo 5 future did not error", false)
                    match r6
                        Ok(v: Array(Byte)) =>
                            Byte: b6 = v.get(0)
                            t.assert_eq_int("echo 6 byte", b6 as Int, 6)
                        Err(_) =>
                            t.assert_true("echo 6 future did not error", false)
                    match r7
                        Ok(v: Array(Byte)) =>
                            Byte: b7 = v.get(0)
                            t.assert_eq_int("echo 7 byte", b7 as Int, 7)
                        Err(_) =>
                            t.assert_true("echo 7 future did not error", false)
                    match r8
                        Ok(v: Array(Byte)) =>
                            Byte: b8 = v.get(0)
                            t.assert_eq_int("echo 8 byte", b8 as Int, 8)
                        Err(_) =>
                            t.assert_true("echo 8 future did not error", false)

    t.print_summary("net.tcp.serve() (stream-based, driver.network accept reactor, 8 concurrent connections)")
    return t.failed
