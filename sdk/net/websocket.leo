# net.websocket — RFC 6455 WebSocket framing + handshake, server side,
# written in Leonardo on top of net.tcp/net.tls (the socket syscalls
# Leonardo genuinely can't do itself).
#
# A WebSocket handshake IS an HTTP/1.1 GET request (RFC 6455 §4.2.1) —
# net.http_server.read_request/read_request_tls already parse it, so
# this module reuses HttpRequest/find_header directly rather than
# re-deriving request parsing. Only the RESPONSE differs from ordinary
# HTTP: a raw "101 Switching Protocols" hand-built onto the connection
# (NOT via HttpResponse/write_response — after this point the connection
# stops being HTTP-framed at all, same manual-string-building style
# net.http_server.write_response_keep_alive already uses for its own
# non-final-response case).
#
# Leonardo has no structural/duck-typed interface conformance
# (compiler/src/typeck.rs's types_compatible is purely nominal — see
# net.https_server's own header comment for the fuller argument), so
# this module follows the SAME precedent net.http_server/net.https_server
# already set: everything transport-agnostic (frame encode, masking,
# Sec-WebSocket-Accept derivation, upgrade-request validation) lives once;
# only the handful of functions that actually touch a connection value
# get a TlsConnection-typed `_tls`/`Tls`-suffixed twin.
#
# Fragmented messages (RFC 6455 §5.4 — a TEXT/BINARY frame with FIN=0
# followed by one or more CONTINUATION frames, the last with FIN=1) are
# reassembled transparently inside recv_message() below; control frames
# (PING/PONG/CLOSE) may interleave between fragments per spec and are
# still answered immediately regardless of a reassembly in progress.
# Client-side connect_ws()/connect_wss() live in net.websocket_client
# (sdk/net/websocket_client.leo), reusing this module's types/consts/
# apply_mask/compute_accept_key.
module net.websocket

import net.tcp
import net.tls
import net.http_server
import core.bytes
import core.strings
import core.binary
import crypto.encoding
import crypto.hashing

# ── Opcodes (RFC 6455 §5.2) and close codes (RFC 6455 §7.4.1). NEVER use
# these as match-arm patterns — a bare IDENT in a Leonardo `match` pattern
# is always a FRESH BINDING, never an equality check against an existing
# const (docs/leonardo-grammar.ebnf's `pattern` production has no "named
# constant" case; confirmed directly in compiler/src/typeck.rs's
# bind_pattern, which unconditionally defines a new binding for
# Pattern::Ident). `match opcode { WS_OP_TEXT => ... }` would silently
# compile to an unconditional first-arm match. All dispatch on these
# below uses `match opcode == WS_OP_X { true => ... }` chains instead,
# matching net.http_server.reason_phrase's own equality-chain style for
# the same reason. ──
public const Int: WS_OP_CONTINUATION = 0
public const Int: WS_OP_TEXT         = 1
public const Int: WS_OP_BINARY       = 2
public const Int: WS_OP_CLOSE        = 8
public const Int: WS_OP_PING         = 9
public const Int: WS_OP_PONG         = 10

public const Int: WS_CLOSE_NORMAL         = 1000
public const Int: WS_CLOSE_PROTOCOL_ERROR = 1002
public const Int: WS_CLOSE_UNSUPPORTED    = 1003
public const Int: WS_CLOSE_TOO_LARGE      = 1009

const String: WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

# Bound on how long close() waits for the peer's echoed CLOSE frame (RFC
# 6455 §7.1.5) before giving up and closing the socket anyway. A single
# recv attempt at this timeout, not a retry loop — a non-responsive peer
# should cost close() at most this long, not a multiple of it.
public const Int: WS_CLOSE_ECHO_TIMEOUT_MS = 2000

# DoS bound on one frame's DECLARED payload length — same rationale as
# net.http_server.MAX_CHUNKED_BODY_BYTES: a malformed/hostile peer's
# declared length must never be trusted unbounded. Reused in
# recv_message() as the CUMULATIVE reassembled-message bound too (a
# single frame's cap alone doesn't bound how large a many-fragment
# message can grow).
const Int: WS_MAX_FRAME_PAYLOAD_BYTES = 16777216

# A second, independent DoS bound the byte cap above doesn't cover: a
# hostile peer sending unbounded zero-byte CONTINUATION frames (each
# individually valid, FIN=0, never advancing the byte count) would spin
# recv_message()'s loop forever without ever exceeding
# WS_MAX_FRAME_PAYLOAD_BYTES. Bounding the fragment COUNT per message
# closes that gap independently of payload size.
const Int: WS_MAX_FRAGMENTS_PER_MESSAGE = 64

public type WsFrame(fin: Bool, opcode: Int, payload: Array(Byte))
public type WsMessage(opcode: Int, payload: Array(Byte))
public type WsError(message: String)

# ── Pure frame codec (transport-agnostic) ──────────────────────────────

# Masks (client->server encode) / unmasks (server-side decode of a
# received frame) — the same operation both directions, XOR is its own
# inverse. Byte has no bitwise methods (confirmed: none anywhere in the
# language) — standard idiom used throughout this codebase (crypto.
# encoding's hex/base64, core.binary's pack/unpack): cast Byte -> Int, do
# the bitwise arithmetic as Int (& | ^ << >> are real language operators,
# always Int-typed), cast back with `as Byte` (truncates mod 256).
public sync fn apply_mask(data: Array(Byte), mask_key: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false => ()
        Int: mb = mask_key.get(i % 4) as Int
        Int: db = data.get(i) as Int
        out.append((db ^ mb) as Byte)
        i = i + 1
    return out

# Encodes one COMPLETE (FIN=1), UNMASKED frame — server frames are never
# masked (RFC 6455 §5.1: "a server MUST NOT mask any frames it sends").
# v1 never sends fragmented (FIN=0) frames itself, matching this module's
# own scope note above.
public fn encode_frame(opcode: Int, payload: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    out.append((128 | (opcode & 15)) as Byte)
    Int: n = payload.len()
    match n <= 125
        true =>
            out.append(n as Byte)
        false =>
            match n <= 65535
                true =>
                    out.append(126 as Byte)
                    out = out.concat(core.binary.pack_u16(n))
                false =>
                    out.append(127 as Byte)
                    out = out.concat(core.binary.pack_u64(n))
    out = out.concat(payload)
    return out

# ── Connection-touching primitives (TCP + TLS twins) ───────────────────
#
# "Read exactly the next frame", blocking with as many recv_bytes calls
# as needed — not an incremental feed-bytes accumulator. TcpConnection/
# TlsConnection.recv_bytes are already blocking (confirmed: no non-
# blocking variant exists for either transport at this layer — as_stream()
# is TCP-only and reactor-based, a different mechanism entirely), and
# every existing incremental-read consumer in this codebase (net.
# http_server.recv_exact, that module's own header-boundary loop,
# sdk_tcp_chat_test.leo's own recv_exact) already uses this same "loop
# calling recv_bytes until N bytes collected" idiom rather than a
# separate accumulator state machine.

# Each recv_bytes() request below is capped at 65536 bytes rather than
# the full remaining `n - result.len()` — an O(n²) allocation-volume
# cliff for a large `n` (a real message payload, not just a small
# frame header) otherwise; see docs/status.md's write-up on
# cluster.rpc.recv_exact, the sibling copy of this exact loop.
sync fn recv_exact(conn: TcpConnection, n: Int) -> Result(Array(Byte))
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Int: want = n - result.len()
        match want > 65536
            true =>
                want = 65536
            false => ()
        Array(Byte): chunk = conn.recv_bytes(want)
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    match result.len() < n
        true => return Err(WsError("connection closed mid-frame"))
        false => return Ok(result)

sync fn recv_exact_tls(conn: TlsConnection, n: Int) -> Result(Array(Byte))
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Int: want = n - result.len()
        match want > 65536
            true =>
                want = 65536
            false => ()
        Array(Byte): chunk = conn.recv_bytes(want)
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    match result.len() < n
        true => return Err(WsError("connection closed mid-frame"))
        false => return Ok(result)

# Reads and fully decodes exactly one frame off `conn`. Server MUST
# reject unmasked client frames (RFC 6455 §5.1 — masking is mandatory
# client->server) — checked before any length/payload parsing, so a
# malicious unmasked frame's declared length is never trusted at all.
# RSV1-3 MUST be 0 (no extensions negotiated in this handshake) — checked
# for spec conformance even though nothing sets them today.
public sync fn read_frame(conn: TcpConnection) -> Result(WsFrame)
    Array(Byte): hdr2 = recv_exact(conn, 2) bail
    Int: b0 = hdr2.get(0) as Int
    Int: b1 = hdr2.get(1) as Int
    Bool: fin = (b0 & 128) != 0
    match (b0 & 112) != 0
        true => return Err(WsError("nonzero RSV bits (no extensions negotiated)"))
        false => ()
    Int: opcode = b0 & 15
    match (b1 & 128) != 0
        false => return Err(WsError("client frame not masked (RFC 6455 5.1 protocol error)"))
        true => ()
    Int: len7 = b1 & 127
    Int: payload_len = len7
    match len7 == 126
        true =>
            Array(Byte): ext = recv_exact(conn, 2) bail
            payload_len = core.binary.unpack_u16(ext, 0)
        false =>
            match len7 == 127
                true =>
                    Array(Byte): ext2 = recv_exact(conn, 8) bail
                    payload_len = core.binary.unpack_u64(ext2, 0)
                false => ()
    match payload_len < 0
        true => return Err(WsError("invalid 64-bit payload length (high bit set)"))
        false => ()
    match payload_len > WS_MAX_FRAME_PAYLOAD_BYTES
        true => return Err(WsError("frame payload exceeds " + (WS_MAX_FRAME_PAYLOAD_BYTES as String) + " bytes"))
        false => ()
    Array(Byte): mask_key = recv_exact(conn, 4) bail
    Array(Byte): masked = recv_exact(conn, payload_len) bail
    return Ok(WsFrame(fin, opcode, apply_mask(masked, mask_key)))

public sync fn read_frame_tls(conn: TlsConnection) -> Result(WsFrame)
    Array(Byte): hdr2 = recv_exact_tls(conn, 2) bail
    Int: b0 = hdr2.get(0) as Int
    Int: b1 = hdr2.get(1) as Int
    Bool: fin = (b0 & 128) != 0
    match (b0 & 112) != 0
        true => return Err(WsError("nonzero RSV bits (no extensions negotiated)"))
        false => ()
    Int: opcode = b0 & 15
    match (b1 & 128) != 0
        false => return Err(WsError("client frame not masked (RFC 6455 5.1 protocol error)"))
        true => ()
    Int: len7 = b1 & 127
    Int: payload_len = len7
    match len7 == 126
        true =>
            Array(Byte): ext = recv_exact_tls(conn, 2) bail
            payload_len = core.binary.unpack_u16(ext, 0)
        false =>
            match len7 == 127
                true =>
                    Array(Byte): ext2 = recv_exact_tls(conn, 8) bail
                    payload_len = core.binary.unpack_u64(ext2, 0)
                false => ()
    match payload_len < 0
        true => return Err(WsError("invalid 64-bit payload length (high bit set)"))
        false => ()
    match payload_len > WS_MAX_FRAME_PAYLOAD_BYTES
        true => return Err(WsError("frame payload exceeds " + (WS_MAX_FRAME_PAYLOAD_BYTES as String) + " bytes"))
        false => ()
    Array(Byte): mask_key = recv_exact_tls(conn, 4) bail
    Array(Byte): masked = recv_exact_tls(conn, payload_len) bail
    return Ok(WsFrame(fin, opcode, apply_mask(masked, mask_key)))

# ── Handshake ────────────────────────────────────────────────────────

public fn compute_accept_key(client_key: String) -> String
    return crypto.encoding.to_base64(crypto.hashing.sha1(core.bytes.from_string(client_key + WS_GUID)))

# RFC 6455 §4.2.1: GET, `Upgrade` header case-insensitive-equals
# "websocket", `Connection` header contains "upgrade" case-insensitively
# (it's a comma-list, e.g. "keep-alive, Upgrade" is valid — a substring
# check, not equality), `Sec-WebSocket-Key` present and non-empty.
public sync fn is_websocket_upgrade_request(req: HttpRequest) -> Bool
    match req.method == "GET"
        false => return false
        true => ()
    match net.http_server.find_header(req.headers, "Upgrade")
        None => return false
        Some(u: String) =>
            match core.strings.equals_ignore_case(core.strings.trim(u), "websocket")
                false => return false
                true => ()
    match net.http_server.find_header(req.headers, "Connection")
        None => return false
        Some(c: String) =>
            match core.strings.contains(core.strings.to_lower(c), "upgrade")
                false => return false
                true => ()
    match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
        None => return false
        Some(k: String) => return k.len() > 0

public sync fn websocket_version_ok(req: HttpRequest) -> Bool
    match net.http_server.find_header(req.headers, "Sec-WebSocket-Version")
        None => return false
        Some(v: String) => return core.strings.trim(v) == "13"

sync fn send_400(conn: TcpConnection) -> ()
    conn.send_bytes(core.bytes.from_string("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"))
    conn.close()
    return ()

sync fn send_400_tls(conn: TlsConnection) -> ()
    conn.send_bytes(core.bytes.from_string("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"))
    conn.close()
    return ()

sync fn send_426(conn: TcpConnection) -> ()
    conn.send_bytes(core.bytes.from_string("HTTP/1.1 426 Upgrade Required\r\nConnection: close\r\nSec-WebSocket-Version: 13\r\nContent-Length: 0\r\n\r\n"))
    conn.close()
    return ()

sync fn send_426_tls(conn: TlsConnection) -> ()
    conn.send_bytes(core.bytes.from_string("HTTP/1.1 426 Upgrade Required\r\nConnection: close\r\nSec-WebSocket-Version: 13\r\nContent-Length: 0\r\n\r\n"))
    conn.close()
    return ()

# ── Application-facing connection wrapper ──────────────────────────────
#
# A stateful interface, not free functions: RFC 6455 §7.1.5 requires
# tracking "did we already send our own Close frame" across separate
# recv_message()/close() calls (an endpoint that already sent its own
# Close must not send a second one on receiving the peer's echo).
# Leonardo's own precedent for state+behavior bound together, fields
# mutated by bare name, is TestReport (sdk/core/testing.leo) and
# TcpConnection/TlsConnection themselves.
public interface WsConnection
    private construct
    TcpConnection: conn
    Bool: close_sent

    sync fn send_close_frame(code: Int, reason: String) -> ()
        Array(Byte): body = core.binary.pack_u16(code).concat(core.bytes.from_string(reason))
        conn.send_bytes(encode_frame(WS_OP_CLOSE, body))
        close_sent = true
        return ()

    # Blocks until one complete text/binary message arrives, transparently
    # reassembling a fragmented one (RFC 6455 §5.4: FIN=0 TEXT/BINARY,
    # then one or more CONTINUATION frames, the last with FIN=1) across
    # as many read_frame() calls as needed. PING is answered with an
    # internal PONG (payload echoed, RFC 6455 §5.5.2) and the loop
    # continues transparently — callers never see PING/PONG frames, and
    # per §5.4 this happens even mid-reassembly. CLOSE is answered
    # (unless this side already sent its own, per §7.1.5) and the
    # underlying connection is closed; Ok(None) signals a clean
    # peer-initiated close (kept distinct from Err, which is reserved for
    # actual I/O/protocol failures — mirrors Cursor.read_timeout's
    # existing Option-for-"nothing further, cleanly" idiom rather than
    # overloading Err for expected control flow).
    public sync fn recv_message() -> Result(Option(WsMessage))
        Bool: frag_active = false
        Int: frag_opcode = 0
        Int: frag_count = 0
        Array(Byte): frag_buffer = []
        loop
            match read_frame(conn)
                Err(e: WsError) =>
                    send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "")
                    conn.close()
                    return Err(e)
                Ok(frame: WsFrame) =>
                    match frame.opcode == WS_OP_TEXT or frame.opcode == WS_OP_BINARY
                        true =>
                            match frag_active
                                true =>
                                    send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "new data frame while a fragmented message is in progress")
                                    conn.close()
                                    return Err(WsError("new data frame while a fragmented message is in progress"))
                                false =>
                                    match frame.fin
                                        true => return Ok(Some(WsMessage(frame.opcode, frame.payload)))
                                        false =>
                                            frag_active = true
                                            frag_opcode = frame.opcode
                                            frag_count = 1
                                            frag_buffer = frame.payload
                        false =>
                            match frame.opcode == WS_OP_CONTINUATION
                                true =>
                                    match frag_active
                                        false =>
                                            send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "unexpected continuation frame")
                                            conn.close()
                                            return Err(WsError("unexpected continuation frame (no fragmented message in progress)"))
                                        true =>
                                            frag_count = frag_count + 1
                                            match frag_count > WS_MAX_FRAGMENTS_PER_MESSAGE or frag_buffer.len() + frame.payload.len() > WS_MAX_FRAME_PAYLOAD_BYTES
                                                true =>
                                                    send_close_frame(WS_CLOSE_TOO_LARGE, "")
                                                    conn.close()
                                                    return Err(WsError("fragmented message exceeds size/count bound"))
                                                false =>
                                                    frag_buffer = frag_buffer.concat(frame.payload)
                                                    match frame.fin
                                                        true =>
                                                            frag_active = false
                                                            return Ok(Some(WsMessage(frag_opcode, frag_buffer)))
                                                        false => ()
                                false =>
                                    match frame.opcode == WS_OP_PING
                                        true =>
                                            conn.send_bytes(encode_frame(WS_OP_PONG, frame.payload))
                                        false =>
                                            match frame.opcode == WS_OP_PONG
                                                true => ()
                                                false =>
                                                    match frame.opcode == WS_OP_CLOSE
                                                        true =>
                                                            match close_sent
                                                                true => ()
                                                                false => send_close_frame(WS_CLOSE_NORMAL, "")
                                                            conn.close()
                                                            return Ok(None)
                                                        false =>
                                                            send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "unexpected opcode")
                                                            conn.close()
                                                            return Err(WsError("unexpected opcode " + (frame.opcode as String)))
        return Err(WsError("unreachable"))

    public sync fn send_text(text: String) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_TEXT, core.bytes.from_string(text)))
        return Ok(())

    public sync fn send_binary(data: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_BINARY, data))
        return Ok(())

    public sync fn send_ping(payload: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_PING, payload))
        return Ok(())

    # Application-initiated close. Waits, bounded by WS_CLOSE_ECHO_TIMEOUT_
    # MS, for the peer's echoed CLOSE frame (RFC 6455 §7.1.5) via
    # TcpConnection.set_recv_timeout (SO_RCVTIMEO on the underlying fd) —
    # a single read_frame() attempt, not a loop, so a non-responsive peer
    # costs close() at most one timeout, never more. The frame's content
    # is intentionally not inspected: whether it's the expected CLOSE echo,
    # some other frame, or nothing at all (timeout), the outcome is the
    # same — close the socket. A caller wanting to actually observe the
    # peer's close code/reason should drive its own recv_message() loop
    # instead — its CLOSE branch already handles the echo correctly.
    #
    # Only bounds THIS runtime's own recv_bytes fallback path — same
    # documented scope limit as TcpConnection.as_stream(): if a third-
    # party driver.network is dispatching recv_bytes, set_recv_timeout's
    # setsockopt on the raw fd may not apply to however that driver
    # actually receives data.
    public sync fn close(code: Int, reason: String) -> ()
        match close_sent
            true => ()
            false => send_close_frame(code, reason)
        conn.set_recv_timeout(WS_CLOSE_ECHO_TIMEOUT_MS)
        match read_frame(conn)
            Ok(frame: WsFrame) => ()
            Err(e: WsError) => ()
        conn.close()
        return ()

public interface WsConnectionTls
    private construct
    TlsConnection: conn
    Bool: close_sent

    sync fn send_close_frame(code: Int, reason: String) -> ()
        Array(Byte): body = core.binary.pack_u16(code).concat(core.bytes.from_string(reason))
        conn.send_bytes(encode_frame(WS_OP_CLOSE, body))
        close_sent = true
        return ()

    public sync fn recv_message() -> Result(Option(WsMessage))
        Bool: frag_active = false
        Int: frag_opcode = 0
        Int: frag_count = 0
        Array(Byte): frag_buffer = []
        loop
            match read_frame_tls(conn)
                Err(e: WsError) =>
                    send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "")
                    conn.close()
                    return Err(e)
                Ok(frame: WsFrame) =>
                    match frame.opcode == WS_OP_TEXT or frame.opcode == WS_OP_BINARY
                        true =>
                            match frag_active
                                true =>
                                    send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "new data frame while a fragmented message is in progress")
                                    conn.close()
                                    return Err(WsError("new data frame while a fragmented message is in progress"))
                                false =>
                                    match frame.fin
                                        true => return Ok(Some(WsMessage(frame.opcode, frame.payload)))
                                        false =>
                                            frag_active = true
                                            frag_opcode = frame.opcode
                                            frag_count = 1
                                            frag_buffer = frame.payload
                        false =>
                            match frame.opcode == WS_OP_CONTINUATION
                                true =>
                                    match frag_active
                                        false =>
                                            send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "unexpected continuation frame")
                                            conn.close()
                                            return Err(WsError("unexpected continuation frame (no fragmented message in progress)"))
                                        true =>
                                            frag_count = frag_count + 1
                                            match frag_count > WS_MAX_FRAGMENTS_PER_MESSAGE or frag_buffer.len() + frame.payload.len() > WS_MAX_FRAME_PAYLOAD_BYTES
                                                true =>
                                                    send_close_frame(WS_CLOSE_TOO_LARGE, "")
                                                    conn.close()
                                                    return Err(WsError("fragmented message exceeds size/count bound"))
                                                false =>
                                                    frag_buffer = frag_buffer.concat(frame.payload)
                                                    match frame.fin
                                                        true =>
                                                            frag_active = false
                                                            return Ok(Some(WsMessage(frag_opcode, frag_buffer)))
                                                        false => ()
                                false =>
                                    match frame.opcode == WS_OP_PING
                                        true =>
                                            conn.send_bytes(encode_frame(WS_OP_PONG, frame.payload))
                                        false =>
                                            match frame.opcode == WS_OP_PONG
                                                true => ()
                                                false =>
                                                    match frame.opcode == WS_OP_CLOSE
                                                        true =>
                                                            match close_sent
                                                                true => ()
                                                                false => send_close_frame(WS_CLOSE_NORMAL, "")
                                                            conn.close()
                                                            return Ok(None)
                                                        false =>
                                                            send_close_frame(WS_CLOSE_PROTOCOL_ERROR, "unexpected opcode")
                                                            conn.close()
                                                            return Err(WsError("unexpected opcode " + (frame.opcode as String)))
        return Err(WsError("unreachable"))

    public sync fn send_text(text: String) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_TEXT, core.bytes.from_string(text)))
        return Ok(())

    public sync fn send_binary(data: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_BINARY, data))
        return Ok(())

    public sync fn send_ping(payload: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame(WS_OP_PING, payload))
        return Ok(())

    # Same bounded-wait mechanism and scope limits as WsConnection.close()
    # above — see its comment.
    public sync fn close(code: Int, reason: String) -> ()
        match close_sent
            true => ()
            false => send_close_frame(code, reason)
        conn.set_recv_timeout(WS_CLOSE_ECHO_TIMEOUT_MS)
        match read_frame_tls(conn)
            Ok(frame: WsFrame) => ()
            Err(e: WsError) => ()
        conn.close()
        return ()

# Validates the handshake (sending 426/400 and returning Err on failure —
# the connection is already closed by the send_4xx helper in that case),
# computes Sec-WebSocket-Accept, writes the 101 response, and returns a
# ready-to-use WsConnection.
public sync fn accept(conn: TcpConnection, req: HttpRequest) -> Result(WsConnection)
    match websocket_version_ok(req)
        false =>
            send_426(conn)
            return Err(WsError("unsupported/missing Sec-WebSocket-Version (require 13)"))
        true => ()
    match is_websocket_upgrade_request(req)
        false =>
            send_400(conn)
            return Err(WsError("not a valid WebSocket upgrade request"))
        true =>
            match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                None =>
                    send_400(conn)
                    return Err(WsError("missing Sec-WebSocket-Key"))
                Some(key: String) =>
                    String: accept_val = compute_accept_key(key)
                    String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                    conn.send_bytes(core.bytes.from_string(head))
                    return Ok(WsConnection(conn, false))

public sync fn accept_tls(conn: TlsConnection, req: HttpRequest) -> Result(WsConnectionTls)
    match websocket_version_ok(req)
        false =>
            send_426_tls(conn)
            return Err(WsError("unsupported/missing Sec-WebSocket-Version (require 13)"))
        true => ()
    match is_websocket_upgrade_request(req)
        false =>
            send_400_tls(conn)
            return Err(WsError("not a valid WebSocket upgrade request"))
        true =>
            match net.http_server.find_header(req.headers, "Sec-WebSocket-Key")
                None =>
                    send_400_tls(conn)
                    return Err(WsError("missing Sec-WebSocket-Key"))
                Some(key: String) =>
                    String: accept_val = compute_accept_key(key)
                    String: head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " + accept_val + "\r\n\r\n"
                    conn.send_bytes(core.bytes.from_string(head))
                    return Ok(WsConnectionTls(conn, false))

# ── Explicitly deferred (v1 limitations, not silently missing) ────────
#
# 1. Fragmented message reassembly — buffering CONTINUATION frames until
#    FIN=1 while still answering interleaved control frames per RFC 6455
#    §5.4. The one genuinely new state-machine shape with no existing
#    Leonardo precedent at all (see this module's own header comment).
# 2. Bounded/timeout application-initiated close() — blocked on a
#    recv_bytes-level timeout primitive that doesn't exist symmetrically
#    for TCP/TLS today (same gap write_response_keep_alive documents).
