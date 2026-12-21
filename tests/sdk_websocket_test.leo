# sdk_websocket_test.leo — net.websocket correctness against a real
# loopback client+server, matching tests/sdk_http_server_test.leo/
# tests/sdk_tcp_chat_test.leo's own real-socket/future-fn conventions.
#
# A real Leonardo WebSocket *client* doesn't exist yet (net.websocket's
# own header comment: server-side v1, connect_ws() explicitly deferred),
# so this file hand-rolls its own small, test-local, non-public masked-
# frame client encoder — the same precedent tests/sdk_tcp_chat_test.leo
# already set for its own length-prefixed protocol. This proves internal
# frame-codec/handshake/close correctness and gives fast CI coverage; it
# is NOT the interop proof — that's runtime/ws_client_probe.py, a
# completely independent, from-scratch RFC 6455 implementation in
# Python's stdlib, run against examples/ws_echo_server.leo by
# runtime/demo_ws_smoke.sh.
module tests.sdk_websocket_test

import net.tcp
import net.http_server
import net.websocket
import core.bytes
import core.strings
import core.binary
import core.testing

const Int: PORT = 59260

# Test-only masked-frame client encoder (fixed mask key — deterministic
# tests) — NOT net.websocket.encode_frame (server-only, always unmasked).
# Only used for payloads <= 125 bytes; the extended-length forms are
# already covered directly by the pure encode_frame unit tests below.
sync fn client_encode(opcode: Int, payload: Array(Byte)) -> Array(Byte)
    return client_encode_frag(true, opcode, payload)

# Same as client_encode but with explicit FIN control, for building
# fragmented (RFC 6455 §5.4) frame sequences — FIN=0 on all but the
# last frame of a message.
sync fn client_encode_frag(fin: Bool, opcode: Int, payload: Array(Byte)) -> Array(Byte)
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
    Int: b0 = opcode & 15
    match fin
        true =>
            b0 = 128 | b0
        false => ()
    Array(Byte): out = []
    out.append(b0 as Byte)
    out.append((128 | masked.len()) as Byte)
    out = out.concat(mask_key)
    out = out.concat(masked)
    return out

sync fn handshake_request(key: String) -> Array(Byte)
    String: req = "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
    return core.bytes.from_string(req)

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Err(e: HttpServerError) => conn.close()
        Ok(req: HttpRequest) =>
            match net.websocket.accept(conn, req)
                Err(e: WsError) => ()
                Ok(ws: WsConnection) =>
                    loop
                        match ws.recv_message()
                            Err(e: WsError) => break
                            Ok(maybe_msg: Option(WsMessage)) =>
                                match maybe_msg
                                    None => break
                                    Some(msg: WsMessage) =>
                                        match msg.opcode == net.websocket.WS_OP_TEXT
                                            true => ws.send_text(core.bytes.to_string(msg.payload))
                                            false => ws.send_binary(msg.payload)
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

    # ── Pure unit tests: encode_frame's 3 length-encoding forms, no
    # sockets ──────────────────────────────────────────────────────────
    Array(Byte): payload125 = []
    Int: k125 = 0
    loop
        match k125 >= 125
            true => break
            false =>
                payload125.append(97 as Byte)
                k125 = k125 + 1
    Array(Byte): f125 = net.websocket.encode_frame(net.websocket.WS_OP_BINARY, payload125)
    t.assert_eq_int("encode_frame 125-byte payload: 1-byte length form", f125.get(1) as Int, 125)

    Array(Byte): payload126 = []
    Int: k126 = 0
    loop
        match k126 >= 126
            true => break
            false =>
                payload126.append(97 as Byte)
                k126 = k126 + 1
    Array(Byte): f126 = net.websocket.encode_frame(net.websocket.WS_OP_BINARY, payload126)
    t.assert_eq_int("encode_frame 126-byte payload: extended-16 marker byte", f126.get(1) as Int, 126)
    t.assert_eq_int("encode_frame 126-byte payload: extended-16 length field", core.binary.unpack_u16(f126, 2), 126)

    Array(Byte): payload70000 = []
    Int: k70000 = 0
    loop
        match k70000 >= 70000
            true => break
            false =>
                payload70000.append(98 as Byte)
                k70000 = k70000 + 1
    Array(Byte): f70000 = net.websocket.encode_frame(net.websocket.WS_OP_BINARY, payload70000)
    t.assert_eq_int("encode_frame 70000-byte payload: extended-64 marker byte", f70000.get(1) as Int, 127)
    t.assert_eq_int("encode_frame 70000-byte payload: extended-64 length field", core.binary.unpack_u64(f70000, 2), 70000)

    # ── RFC 6455 §1.3's own worked handshake example (exact KAT) ───────
    t.assert_eq_string("Sec-WebSocket-Accept KAT (RFC 6455 1.3)", net.websocket.compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, 6)

            # 1) Handshake success + real 101 response
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 1 connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    Array(Byte): resp = conn.recv_bytes(4096)
                    String: resp_s = core.bytes.to_string(resp)
                    t.assert_true("101 Switching Protocols returned", core.strings.contains(resp_s, "101 Switching Protocols"))
                    t.assert_true("Sec-WebSocket-Accept matches KAT", core.strings.contains(resp_s, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="))

                    # 2) Text round-trip
                    conn.send_bytes(client_encode(net.websocket.WS_OP_TEXT, core.bytes.from_string("hello ws")))
                    Array(Byte): echoed = conn.recv_bytes(4096)
                    t.assert_true("text echoed back", core.strings.contains(core.bytes.to_string(echoed), "hello ws"))

                    # 3) Ping/pong (transparent — never surfaced to recv_message)
                    conn.send_bytes(client_encode(net.websocket.WS_OP_PING, core.bytes.from_string("hi")))
                    Array(Byte): pong = conn.recv_bytes(4096)
                    t.assert_eq_int("pong opcode", (pong.get(0) as Int) & 15, net.websocket.WS_OP_PONG)

                    # 4) Clean close handshake
                    conn.send_bytes(client_encode(net.websocket.WS_OP_CLOSE, core.binary.pack_u16(1000)))
                    Array(Byte): close_echo = conn.recv_bytes(4096)
                    t.assert_eq_int("close echoed opcode", (close_echo.get(0) as Int) & 15, net.websocket.WS_OP_CLOSE)
                    Array(Byte): after = conn.recv_bytes(1)
                    t.assert_eq_int("connection actually closed after close handshake", after.len(), 0)
                    conn.close()

            # 5) Masked-frame requirement: unmasked client frame is rejected
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 2 connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    Array(Byte): unmasked = []
                    Int: text_op = net.websocket.WS_OP_TEXT
                    unmasked.append((128 | text_op) as Byte)
                    unmasked.append(5 as Byte)
                    unmasked = unmasked.concat(core.bytes.from_string("hello"))
                    conn.send_bytes(unmasked)
                    Array(Byte): close_resp = conn.recv_bytes(4096)
                    t.assert_true("unmasked frame rejected with a Close frame", ((close_resp.get(0) as Int) & 15) == net.websocket.WS_OP_CLOSE)
                    conn.close()

            # 6) Fragmented message reassembly (RFC 6455 §5.4): 3 frames
            # (FIN=0 TEXT, FIN=0 CONTINUATION, FIN=1 CONTINUATION) must be
            # transparently reassembled into one message before echoing.
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 3 connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    conn.send_bytes(client_encode_frag(false, net.websocket.WS_OP_TEXT, core.bytes.from_string("hello ")))
                    conn.send_bytes(client_encode_frag(false, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("fragmented ")))
                    conn.send_bytes(client_encode_frag(true, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("world")))
                    Array(Byte): reassembled = conn.recv_bytes(4096)
                    t.assert_true("fragmented message reassembled and echoed back", core.strings.contains(core.bytes.to_string(reassembled), "hello fragmented world"))
                    conn.close()

            # 6b) Protocol error: a new data frame arrives while a
            # fragmented message is already in progress (RFC 6455 §5.4
            # forbids interleaving two different data messages).
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 3b connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    conn.send_bytes(client_encode_frag(false, net.websocket.WS_OP_TEXT, core.bytes.from_string("partial")))
                    conn.send_bytes(client_encode_frag(true, net.websocket.WS_OP_TEXT, core.bytes.from_string("interrupting")))
                    Array(Byte): close_resp2 = conn.recv_bytes(4096)
                    t.assert_true("interleaved data frame rejected with a Close frame", ((close_resp2.get(0) as Int) & 15) == net.websocket.WS_OP_CLOSE)
                    conn.close()

            # 6c) Protocol error: a CONTINUATION frame with no fragmented
            # message in progress.
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 3c connected", false)
                Ok(conn) =>
                    conn.send_bytes(handshake_request("dGhlIHNhbXBsZSBub25jZQ=="))
                    conn.recv_bytes(4096)
                    conn.send_bytes(client_encode_frag(true, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("orphan")))
                    Array(Byte): close_resp3 = conn.recv_bytes(4096)
                    t.assert_true("orphan continuation frame rejected with a Close frame", ((close_resp3.get(0) as Int) & 15) == net.websocket.WS_OP_CLOSE)
                    conn.close()

            # 7) Handshake rejection: missing Sec-WebSocket-Key -> 400
            match net.tcp.connect("127.0.0.1", PORT)
                Err(_) => t.assert_true("client 4 connected", false)
                Ok(conn) =>
                    conn.send_bytes(core.bytes.from_string("GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n\r\n"))
                    Array(Byte): bad_resp = conn.recv_bytes(4096)
                    t.assert_true("missing Sec-WebSocket-Key -> 400", core.strings.contains(core.bytes.to_string(bad_resp), "400"))
                    conn.close()

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.websocket (RFC 6455 handshake + framing, real sockets)")
    return t.failed
