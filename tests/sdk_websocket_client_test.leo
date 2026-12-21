# sdk_websocket_client_test.leo — net.websocket_client correctness: pure
# parse_ws_url/encode_frame_masked_with_key unit tests, a real loopback
# round-trip against net.websocket's own accept()-based server, a
# masking self-check + client-side ping/pong exchange driven by a raw
# net.tcp peer (bypassing net.websocket's own unmask logic, so a bug in
# the new client-side masking code can't hide behind the also-tested
# server-side unmask logic), and handshake rejection on a non-101
# response. runtime/demo_ws_client_smoke.sh is the external interop
# proof (an independent, from-scratch Python RFC 6455 SERVER, mirroring
# runtime/ws_client_probe.py's own role for the server side) — this file
# is internal correctness coverage, matching sdk_websocket_test.leo's
# own stated split.
module tests.sdk_websocket_client_test

import net.tcp
import net.http
import net.http_server
import net.websocket
import net.websocket_client
import core.bytes
import core.strings
import core.binary
import core.testing

const Int: PORT                 = 59261
const Int: RAW_PORT             = 59262
const Int: REJECT_PORT          = 59263
const Int: FRAG_PORT            = 59264
const Int: FRAG_INTERLEAVE_PORT = 59265
const Int: FRAG_ORPHAN_PORT     = 59266

global Bool: g_mask_ok          = false
global Bool: g_pong_opcode_ok   = false
global Bool: g_pong_masked_ok   = false
global Bool: g_pong_payload_ok  = false

# ── Real WS server (net.websocket.accept()-based), for the happy-path
# round-trip below — identical shape to examples/ws_echo_server.leo /
# tests/sdk_websocket_test.leo's own accept_loop. ─────────────────────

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

# ── Raw peer: parses the handshake itself (reusing net.http_server.
# read_request + net.websocket.compute_accept_key, the same pieces
# connect_ws itself is built from) but then drops to raw
# recv_bytes/send_bytes for the actual frame exchange — deliberately
# NOT going through net.websocket's own WsConnection, so this observes
# exactly what net.websocket_client puts on the wire. ─────────────────

future fn raw_peer(listener: TcpListener) -> ()
    match listener.accept()
        Err(e: NetError) => return ()
        Ok(conn: TcpConnection) =>
            match net.http_server.read_request(conn)
                Err(e: HttpServerError) =>
                    conn.close()
                    return ()
                Ok(req: HttpRequest) =>
                    match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                        None =>
                            conn.close()
                            return ()
                        Some(key: String) =>
                            String: accept_val = net.websocket.compute_accept_key(key)
                            String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                            conn.send_bytes(core.bytes.from_string(head))

                            # First frame from the client — verify the MASK bit (RFC 6455
                            # 5.1: client frames MUST be masked). Payload correctness is
                            # already covered end-to-end by the round-trip test above; only
                            # the mask bit matters here.
                            Array(Byte): hdr2 = conn.recv_bytes(2)
                            Int: b1 = hdr2.get(1) as Int
                            g_mask_ok = (b1 & 128) != 0
                            Int: mlen = b1 & 127
                            Array(Byte): discard1 = conn.recv_bytes(4 + mlen)

                            # Server-initiated PING -> assert the client auto-replies PONG,
                            # masked, with the same payload (net.websocket_client.
                            # WsClientConnection.recv_message's transparent-ping-reply path).
                            Array(Byte): ping_payload = core.bytes.from_string("pingdata")
                            conn.send_bytes(net.websocket.encode_frame(net.websocket.WS_OP_PING, ping_payload))
                            Array(Byte): pong_hdr2 = conn.recv_bytes(2)
                            Int: pb0 = pong_hdr2.get(0) as Int
                            Int: pb1 = pong_hdr2.get(1) as Int
                            g_pong_opcode_ok = (pb0 & 15) == net.websocket.WS_OP_PONG
                            g_pong_masked_ok = (pb1 & 128) != 0
                            Int: plen = pb1 & 127
                            Array(Byte): pong_rest = conn.recv_bytes(4 + plen)
                            Array(Byte): pong_mask_key = pong_rest.copy(0, 4)
                            Array(Byte): pong_masked_payload = pong_rest.copy(4, pong_rest.len())
                            Array(Byte): pong_payload = net.websocket.apply_mask(pong_masked_payload, pong_mask_key)
                            g_pong_payload_ok = core.bytes.to_string(pong_payload) == "pingdata"

                            conn.close()
    return ()

# ── Fragmented message reassembly (RFC 6455 §5.4), server -> client.
# net.websocket.encode_frame always sends FIN=1, so a raw, unmasked
# (server frames MUST NOT be masked) FIN-controllable encoder is needed
# here to build a multi-frame sequence — only used for payloads <= 125
# bytes, matching this file's other hand-rolled frame helpers. ────────

sync fn server_encode_frag(fin: Bool, opcode: Int, payload: Array(Byte)) -> Array(Byte)
    Int: b0 = opcode & 15
    match fin
        true =>
            b0 = 128 | b0
        false => ()
    Array(Byte): out = []
    out.append(b0 as Byte)
    out.append(payload.len() as Byte)
    out = out.concat(payload)
    return out

future fn frag_peer(listener: TcpListener) -> ()
    match listener.accept()
        Err(e: NetError) => return ()
        Ok(conn: TcpConnection) =>
            match net.http_server.read_request(conn)
                Err(e: HttpServerError) =>
                    conn.close()
                    return ()
                Ok(req: HttpRequest) =>
                    match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                        None =>
                            conn.close()
                            return ()
                        Some(key: String) =>
                            String: accept_val = net.websocket.compute_accept_key(key)
                            String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                            conn.send_bytes(core.bytes.from_string(head))
                            conn.send_bytes(server_encode_frag(false, net.websocket.WS_OP_TEXT, core.bytes.from_string("hello ")))
                            conn.send_bytes(server_encode_frag(false, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("fragmented ")))
                            conn.send_bytes(server_encode_frag(true, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("world")))
                            conn.close()
    return ()

future fn frag_interleave_peer(listener: TcpListener) -> ()
    match listener.accept()
        Err(e: NetError) => return ()
        Ok(conn: TcpConnection) =>
            match net.http_server.read_request(conn)
                Err(e: HttpServerError) =>
                    conn.close()
                    return ()
                Ok(req: HttpRequest) =>
                    match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                        None =>
                            conn.close()
                            return ()
                        Some(key: String) =>
                            String: accept_val = net.websocket.compute_accept_key(key)
                            String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                            conn.send_bytes(core.bytes.from_string(head))
                            conn.send_bytes(server_encode_frag(false, net.websocket.WS_OP_TEXT, core.bytes.from_string("partial")))
                            conn.send_bytes(server_encode_frag(true, net.websocket.WS_OP_TEXT, core.bytes.from_string("interrupting")))
                            conn.close()
    return ()

future fn frag_orphan_peer(listener: TcpListener) -> ()
    match listener.accept()
        Err(e: NetError) => return ()
        Ok(conn: TcpConnection) =>
            match net.http_server.read_request(conn)
                Err(e: HttpServerError) =>
                    conn.close()
                    return ()
                Ok(req: HttpRequest) =>
                    match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                        None =>
                            conn.close()
                            return ()
                        Some(key: String) =>
                            String: accept_val = net.websocket.compute_accept_key(key)
                            String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                            conn.send_bytes(core.bytes.from_string(head))
                            conn.send_bytes(server_encode_frag(true, net.websocket.WS_OP_CONTINUATION, core.bytes.from_string("orphan")))
                            conn.close()
    return ()

# ── Plain HTTP peer (no WebSocket upgrade at all) — for the handshake-
# rejection test: connect_ws must return Err on a non-101 response. ───

future fn plain_http_peer(listener: TcpListener) -> ()
    match listener.accept()
        Err(e: NetError) => return ()
        Ok(conn: TcpConnection) =>
            conn.recv_bytes(4096)
            conn.send_bytes(core.bytes.from_string("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"))
            conn.close()
    return ()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── parse_ws_url unit tests ─────────────────────────────────────────
    match net.websocket_client.parse_ws_url("ws://example.com/foo/bar")
        None => t.assert_true("parse_ws_url ws:// with path parsed", false)
        Some(p: UrlParts) =>
            t.assert_eq_string("parse_ws_url scheme", p.scheme, "ws")
            t.assert_eq_string("parse_ws_url host", p.host, "example.com")
            t.assert_eq_int("parse_ws_url default port 80", p.port, 80)
            t.assert_eq_string("parse_ws_url path", p.path, "/foo/bar")

    match net.websocket_client.parse_ws_url("wss://example.com:8443")
        None => t.assert_true("parse_ws_url wss:// no path parsed", false)
        Some(p2: UrlParts) =>
            t.assert_eq_string("parse_ws_url wss scheme", p2.scheme, "wss")
            t.assert_eq_int("parse_ws_url explicit port", p2.port, 8443)
            t.assert_eq_string("parse_ws_url default path", p2.path, "/")

    match net.websocket_client.parse_ws_url("wss://example.com")
        None => t.assert_true("parse_ws_url wss:// default port parsed", false)
        Some(p3: UrlParts) => t.assert_eq_int("parse_ws_url wss default port 443", p3.port, 443)

    match net.websocket_client.parse_ws_url("http://example.com/")
        None => t.assert_true("parse_ws_url rejects http:// scheme", true)
        Some(p4: UrlParts) => t.assert_true("parse_ws_url rejects http:// scheme", false)

    # ── encode_frame_masked_with_key unit tests (exact bytes, known key) ─
    Array(Byte): mask_key = []
    mask_key.append(10 as Byte)
    mask_key.append(20 as Byte)
    mask_key.append(30 as Byte)
    mask_key.append(40 as Byte)
    Array(Byte): small = net.websocket_client.encode_frame_masked_with_key(net.websocket.WS_OP_TEXT, core.bytes.from_string("hi"), mask_key)
    t.assert_eq_int("encode_frame_masked_with_key: total length", small.len(), 8)
    t.assert_eq_int("encode_frame_masked_with_key: FIN+opcode byte", small.get(0) as Int, 129)
    t.assert_eq_int("encode_frame_masked_with_key: MASK bit + length byte", small.get(1) as Int, 130)
    t.assert_eq_int("encode_frame_masked_with_key: mask key byte 0", small.get(2) as Int, 10)
    t.assert_eq_int("encode_frame_masked_with_key: masked payload byte 0", small.get(6) as Int, 98)
    t.assert_eq_int("encode_frame_masked_with_key: masked payload byte 1", small.get(7) as Int, 125)

    Array(Byte): payload126 = []
    Int: k126 = 0
    loop
        match k126 >= 126
            true => break
            false =>
                payload126.append(97 as Byte)
                k126 = k126 + 1
    Array(Byte): f126 = net.websocket_client.encode_frame_masked_with_key(net.websocket.WS_OP_BINARY, payload126, mask_key)
    t.assert_eq_int("encode_frame_masked_with_key 126-byte payload: marker byte", f126.get(1) as Int, 254)
    t.assert_eq_int("encode_frame_masked_with_key 126-byte payload: length field", core.binary.unpack_u16(f126, 2), 126)
    t.assert_eq_int("encode_frame_masked_with_key 126-byte payload: total length", f126.len(), 2 + 2 + 4 + 126)

    Array(Byte): payload70000 = []
    Int: k70000 = 0
    loop
        match k70000 >= 70000
            true => break
            false =>
                payload70000.append(98 as Byte)
                k70000 = k70000 + 1
    Array(Byte): f70000 = net.websocket_client.encode_frame_masked_with_key(net.websocket.WS_OP_BINARY, payload70000, mask_key)
    t.assert_eq_int("encode_frame_masked_with_key 70000-byte payload: marker byte", f70000.get(1) as Int, 255)
    t.assert_eq_int("encode_frame_masked_with_key 70000-byte payload: length field", core.binary.unpack_u64(f70000, 2), 70000)
    t.assert_eq_int("encode_frame_masked_with_key 70000-byte payload: total length", f70000.len(), 2 + 8 + 4 + 70000)

    # ── Real loopback round-trip: net.websocket.accept() server + net.
    # websocket_client.connect_ws() client ──────────────────────────────
    match net.tcp.listen(PORT)
        Err(e: NetError) => t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener: TcpListener) =>
            Promise(()): server = accept_loop(listener, 1)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws succeeded", false)
                Ok(client: WsClientConnection) =>
                    match client.send_text("hello from client")
                        Err(e: WsError) => t.assert_true("send_text succeeded", false)
                        Ok(_) => ()
                    match client.recv_message()
                        Err(e: WsError) => t.assert_true("text round-trip received", false)
                        Ok(maybe1: Option(WsMessage)) =>
                            match maybe1
                                None => t.assert_true("text round-trip received (not a close)", false)
                                Some(msg1: WsMessage) =>
                                    t.assert_eq_string("text round-trip payload", core.bytes.to_string(msg1.payload), "hello from client")

                    Array(Byte): bin_payload = []
                    bin_payload.append(1 as Byte)
                    bin_payload.append(2 as Byte)
                    bin_payload.append(3 as Byte)
                    match client.send_binary(bin_payload)
                        Err(e: WsError) => t.assert_true("send_binary succeeded", false)
                        Ok(_) => ()
                    match client.recv_message()
                        Err(e: WsError) => t.assert_true("binary round-trip received", false)
                        Ok(maybe2: Option(WsMessage)) =>
                            match maybe2
                                None => t.assert_true("binary round-trip received (not a close)", false)
                                Some(msg2: WsMessage) =>
                                    t.assert_eq_int("binary round-trip length", msg2.payload.len(), 3)
                                    t.assert_eq_int("binary round-trip last byte", msg2.payload.get(2) as Int, 3)

                    client.close(1000, "")

            Result(()): server_result = server.await()
            listener.close()

    # ── Masking self-check + client-side ping/pong, via a raw net.tcp peer ─
    match net.tcp.listen(RAW_PORT)
        Err(e: NetError) => t.assert_true("listen on raw port succeeded", false)
        Ok(raw_listener: TcpListener) =>
            Promise(()): peer = raw_peer(raw_listener)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (RAW_PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws to raw peer succeeded", false)
                Ok(client2: WsClientConnection) =>
                    client2.send_text("probe")
                    match client2.recv_message()
                        Err(_) => ()
                        Ok(_) => ()
            Result(()): peer_result = peer.await()
            raw_listener.close()

            t.assert_true("client masks outgoing frames (MASK bit set)", g_mask_ok)
            t.assert_true("client replies PONG to a server-initiated PING", g_pong_opcode_ok)
            t.assert_true("client's PONG reply is masked", g_pong_masked_ok)
            t.assert_true("client's PONG payload echoes the PING payload", g_pong_payload_ok)

    # ── Fragmented message reassembly (RFC 6455 §5.4): a server-initiated
    # fragmented message (FIN=0 TEXT, FIN=0 CONTINUATION, FIN=1
    # CONTINUATION) must be transparently reassembled by the client. ────
    match net.tcp.listen(FRAG_PORT)
        Err(e: NetError) => t.assert_true("listen on frag port succeeded", false)
        Ok(frag_listener: TcpListener) =>
            Promise(()): fp = frag_peer(frag_listener)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (FRAG_PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws to frag peer succeeded", false)
                Ok(client3: WsClientConnection) =>
                    match client3.recv_message()
                        Err(e: WsError) => t.assert_true("fragmented message reassembled", false)
                        Ok(maybe3: Option(WsMessage)) =>
                            match maybe3
                                None => t.assert_true("fragmented message reassembled (not a close)", false)
                                Some(msg3: WsMessage) =>
                                    t.assert_eq_string("fragmented message reassembled correctly", core.bytes.to_string(msg3.payload), "hello fragmented world")
                    client3.close(1000, "")
            Result(()): fp_result = fp.await()
            frag_listener.close()

    # ── Protocol error: a new data frame arrives while a fragmented
    # message is already in progress (RFC 6455 §5.4 forbids interleaving
    # two different data messages). ─────────────────────────────────────
    match net.tcp.listen(FRAG_INTERLEAVE_PORT)
        Err(e: NetError) => t.assert_true("listen on frag interleave port succeeded", false)
        Ok(fi_listener: TcpListener) =>
            Promise(()): fip = frag_interleave_peer(fi_listener)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (FRAG_INTERLEAVE_PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws to frag interleave peer succeeded", false)
                Ok(client4: WsClientConnection) =>
                    match client4.recv_message()
                        Err(e: WsError) => t.assert_true("interleaved data frame rejected", true)
                        Ok(_) => t.assert_true("interleaved data frame rejected", false)
            Result(()): fip_result = fip.await()
            fi_listener.close()

    # ── Protocol error: a CONTINUATION frame with no fragmented message
    # in progress. ───────────────────────────────────────────────────────
    match net.tcp.listen(FRAG_ORPHAN_PORT)
        Err(e: NetError) => t.assert_true("listen on frag orphan port succeeded", false)
        Ok(fo_listener: TcpListener) =>
            Promise(()): fop = frag_orphan_peer(fo_listener)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (FRAG_ORPHAN_PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws to frag orphan peer succeeded", false)
                Ok(client5: WsClientConnection) =>
                    match client5.recv_message()
                        Err(e: WsError) => t.assert_true("orphan continuation frame rejected", true)
                        Ok(_) => t.assert_true("orphan continuation frame rejected", false)
            Result(()): fop_result = fop.await()
            fo_listener.close()

    # ── Handshake rejection: connect_ws against a non-101 response ──────
    match net.tcp.listen(REJECT_PORT)
        Err(e: NetError) => t.assert_true("listen on reject port succeeded", false)
        Ok(reject_listener: TcpListener) =>
            Promise(()): rp = plain_http_peer(reject_listener)
            match net.websocket_client.connect_ws("ws://127.0.0.1:" + (REJECT_PORT as String) + "/")
                Err(e: WsError) => t.assert_true("connect_ws rejects a non-101 response", true)
                Ok(_) => t.assert_true("connect_ws rejects a non-101 response", false)
            Result(()): rp_result = rp.await()
            reject_listener.close()

    t.print_summary("net.websocket_client (RFC 6455 client handshake + masked framing, real sockets)")
    return t.failed
