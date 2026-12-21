# sdk_ws_close_timeout_test.leo — WsConnection.close()'s bounded wait for
# the peer's echoed CLOSE frame (T2-8 in docs/status.md).
#
# Reuses tests/sdk_websocket_test.leo's own real-socket/future-fn/masked-
# client-encoder conventions (a real Leonardo WebSocket client doesn't
# exist yet — see that file's header comment for why this hand-rolls a
# test-local client encoder rather than importing one).
#
# Unlike sdk_websocket_test.leo (which only exercises recv_message()'s
# own CLOSE-handling branch — a passive echo of a peer-initiated close),
# this file exercises WsConnection.close() itself: the server calls it
# directly, and the two cases below prove it is bounded rather than
# either "fires and forgets" (never waits) or "hangs forever" (waits
# unconditionally) — timed from the CLIENT side, since the server's
# close() runs on its own future-fn task and isn't otherwise observable.
module tests.sdk_ws_close_timeout_test

import net.tcp
import net.http_server
import net.websocket
import core.bytes
import core.binary
import os.time
import core.testing

const Int: PORT = 59261

sync fn client_encode(opcode: Int, payload: Array(Byte)) -> Array(Byte)
    Array(Byte): mask_key = []
    mask_key.append(17 as Byte)
    mask_key.append(34 as Byte)
    mask_key.append(51 as Byte)
    mask_key.append(68 as Byte)
    Array(Byte): masked = []
    Int: i = 0
    loop
        match i >= payload.len()
            true => break
            false => ()
        Int: mb = mask_key.get(i % 4) as Int
        Int: db = payload.get(i) as Int
        masked.append((db ^ mb) as Byte)
        i = i + 1
    Array(Byte): out = []
    out.append((128 | (opcode & 15)) as Byte)
    out.append((128 | masked.len()) as Byte)
    out = out.concat(mask_key)
    out = out.concat(masked)
    return out

sync fn handshake_request(key: String) -> Array(Byte)
    String: req = "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
    return core.bytes.from_string(req)

# Reads exactly one message (content ignored — both test cases below only
# need a trigger) then calls ws.close() itself, so this test exercises
# close()'s own bounded-wait path rather than recv_message()'s passive
# echo-a-peer-close branch.
future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) => conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) => ()
                Ok(ws: WsConnection) =>
                    match ws.recv_message()
                        Err(e: WsError) => ()
                        Ok(maybe_msg: Option(WsMessage)) => ()
                    ws.close(1000, "server initiated")
    return ()

future fn accept_loop(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): p = handle_one(conn)
            Err(_) => ()
        i = i + 1
    return ()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, 2)

            # Case A: peer promptly echoes the CLOSE frame back — close()
            # should return well before WS_CLOSE_ECHO_TIMEOUT_MS.
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client A connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    conn.send_bytes(client_encode(net.websocket.WS_OP_TEXT, core.bytes.from_string("trigger")))
                    Array(Byte): close_frame = conn.recv_bytes(4096)
                    t.assert_eq_int("server-initiated close: CLOSE frame received", (close_frame.get(0) as Int) & 15, net.websocket.WS_OP_CLOSE)
                    conn.send_bytes(client_encode(net.websocket.WS_OP_CLOSE, core.binary.pack_u16(1000)))
                    Int: t0 = os.time.monotonic_millis()
                    Array(Byte): after = conn.recv_bytes(1)
                    Int: elapsed = os.time.monotonic_millis() - t0
                    t.assert_eq_int("prompt echo: socket actually closed", after.len(), 0)
                    t.assert_true("prompt echo: close() returned quickly (< " + (net.websocket.WS_CLOSE_ECHO_TIMEOUT_MS as String) + "ms bound), got " + (elapsed as String) + "ms", elapsed < net.websocket.WS_CLOSE_ECHO_TIMEOUT_MS)
                    conn.close()

            # Case B: peer never echoes — close() must still give up and
            # close the socket, bounded by WS_CLOSE_ECHO_TIMEOUT_MS (not
            # hang forever, but also not fire-and-forget with zero wait).
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client B connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    conn.send_bytes(client_encode(net.websocket.WS_OP_TEXT, core.bytes.from_string("trigger")))
                    Array(Byte): close_frame2 = conn.recv_bytes(4096)
                    t.assert_eq_int("server-initiated close (no-echo case): CLOSE frame received", (close_frame2.get(0) as Int) & 15, net.websocket.WS_OP_CLOSE)
                    Int: t1 = os.time.monotonic_millis()
                    Array(Byte): after2 = conn.recv_bytes(1)
                    Int: elapsed2 = os.time.monotonic_millis() - t1
                    t.assert_eq_int("no echo: socket eventually closed anyway", after2.len(), 0)
                    t.assert_true("no echo: close() actually waited (>= 1000ms), got " + (elapsed2 as String) + "ms", elapsed2 >= 1000)
                    t.assert_true("no echo: close() bounded, didn't hang (< 6000ms), got " + (elapsed2 as String) + "ms", elapsed2 < 6000)
                    conn.close()

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.websocket close() bounded peer-echo wait (T2-8)")
    return t.failed
