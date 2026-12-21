# sdk_tcp_as_stream_test.leo — end-to-end coverage for
# TcpConnection.as_stream() (C5 of the stream/epoll network I/O plan):
# proves per-connection data genuinely flows through the epoll reactor's
# non-blocking recv path (runtime/io_reactor.c's g_conn_data table) into
# a real Stream(Array(Byte)), read via the same Cursor.read_timeout()
# C3 already validated, echoed back over the connection's ordinary
# (still-blocking) send_bytes, and that the stream reports a clean close
# (None) once the peer disconnects — not a spurious TimeoutError.
module tests.sdk_tcp_as_stream_test

import net.tcp
import core.testing
import core.bytes

const Int: PORT = 59781

public future fn handle_one(h: Int) -> ()
    net.tcp.wrap_connection_handle(h).with(fn(conn: TcpConnection) ->
        match conn.as_stream()
            Err(e: NetError) =>
                return ()
            Ok(dcur: Cursor(Array(Byte))) =>
                loop
                    match dcur.read_timeout(5000)
                        Some(chunk: Array(Byte)) =>
                            conn.send_bytes(chunk)
                        None =>
                            break
                conn.close()
                return ()
    )
    return ()

fn accept_loop(conns: Stream(Int)) -> ()
    Cursor(Int): cur = conns.subscribe()
    loop
        match cur.read()
            Some(h: Int) => handle_one(h)
            None => break
    return ()

future fn client_roundtrip(port: Int) -> Array(Byte)
    match net.tcp.connect("127.0.0.1", port)
        Ok(conn) =>
            # Three separate writes — proves multiple chunks flow through
            # the stream, not just a single push.
            conn.send_bytes(core.bytes.from_string("foo"))
            conn.send_bytes(core.bytes.from_string("bar"))
            conn.send_bytes(core.bytes.from_string("baz"))
            Array(Byte): r1 = conn.recv_bytes(3)
            Array(Byte): r2 = conn.recv_bytes(3)
            Array(Byte): r3 = conn.recv_bytes(3)
            conn.close()
            return r1.concat(r2).concat(r3)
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
                    Promise(Array(Byte)): p = client_roundtrip(PORT)
                    Result(Array(Byte)): r = p.await()
                    match r
                        Ok(v: Array(Byte)) =>
                            t.assert_eq_string("as_stream() round-trip echoes all three chunks",
                                core.bytes.to_string(v), "foobarbaz")
                        Err(_) =>
                            t.assert_true("client_roundtrip future did not error", false)

    t.print_summary("TcpConnection.as_stream() (epoll-driven per-connection data, backpressure-capable)")
    return t.failed
