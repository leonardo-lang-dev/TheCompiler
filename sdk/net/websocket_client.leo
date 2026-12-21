# net.websocket_client — RFC 6455 WebSocket client, written in Leonardo on
# top of net.tcp/net.tls, reusing net.websocket's frame types/consts/
# apply_mask/compute_accept_key (masking is the identical XOR operation
# both directions — RFC 6455 only differs in WHICH side must mask: client
# frames MUST be masked, server frames MUST NOT be — so this module never
# re-derives the wire format, only the mask-direction-specific halves of
# it: masked frame encoding (send) and unmasked-frame enforcement (recv).
#
# Mirrors the established net.http (client) / net.http_server (server)
# module split rather than folding client logic into net.websocket
# itself — see that module's own header comment for why it stayed
# server-side-only in v1.
#
# connect_ws(url)/connect_wss(url) are the primary API — matches the
# `new WebSocket(url)` mental model of every other environment, mirroring
# net.http's own request/get/post URL-based convenience layer.
module net.websocket_client

import net.tcp
import net.tls
import net.http
import net.http_server
import net.websocket
import core.bytes
import core.strings
import core.binary
import crypto.encoding
import os.random

# Mirrors net.websocket's own WS_OP_*/WS_CLOSE_*/WS_MAX_FRAME_PAYLOAD_BYTES
# consts rather than qualifying references to that module's (`public
# const`) — a qualified cross-module const reference used DIRECTLY inside
# a type-inference-sensitive expression (e.g. `net.websocket.WS_OP_TEXT
# as String`, no intermediate binding) type-infers as `Any` and fails at
# codegen; routed through an explicit `Int:` local first it resolves and
# runs correctly, and a plain equality comparison
# (`opcode == net.websocket.WS_OP_TEXT`) works fine directly — a narrow,
# real gap (nothing in the SDK had referenced another module's `const`
# before this file), but not the "cross-module const totally broken"
# story it might look like from a single failing cast. Duplicating these
# 10 RFC 6455-fixed values here anyway, since they can never drift (the
# spec fixes them) and it avoids threading a local `Int:` through every
# comparison and error-message cast below — unlike net.websocket's own
# apply_mask/compute_accept_key, which are real shared LOGIC and stayed
# genuinely reused via ordinary cross-module `fn` calls (those work
# fine; this is `const` access specifically).
const Int: WS_OP_CONTINUATION = 0
const Int: WS_OP_TEXT         = 1
const Int: WS_OP_BINARY       = 2
const Int: WS_OP_CLOSE        = 8
const Int: WS_OP_PING         = 9
const Int: WS_OP_PONG         = 10

const Int: WS_CLOSE_NORMAL         = 1000
const Int: WS_CLOSE_PROTOCOL_ERROR = 1002
const Int: WS_CLOSE_UNSUPPORTED    = 1003
const Int: WS_CLOSE_TOO_LARGE      = 1009

const Int: WS_MAX_FRAME_PAYLOAD_BYTES = 16777216

# Second DoS bound (mirrors net.websocket's own — see that module's
# comment): a hostile server sending unbounded zero-byte CONTINUATION
# frames would never hit the byte cap above but would spin
# recv_message()'s loop forever without it.
const Int: WS_MAX_FRAGMENTS_PER_MESSAGE = 64

type HandshakeResponse(status: Int, headers: Array(HttpHeader), leftover: Array(Byte))

# ── URL parsing ─────────────────────────────────────────────────────────
#
# net.http.parse_url only recognizes http://https:// (and its scan helper
# parse_url_rest is module-private) — this mirrors that same scan shape
# (scheme -> host -> optional :port -> path) for ws://wss://, reusing
# net.http's already-public UrlParts type rather than inventing a
# near-duplicate.
public fn parse_ws_url(url: String) -> Option(UrlParts)
    Int: n = url.len()
    match n >= 5 and url.substring(0, 5) == "ws://"
        true  => return ws_url_rest(url, 5, "ws", 80)
        false =>
            match n >= 6 and url.substring(0, 6) == "wss://"
                true  => return ws_url_rest(url, 6, "wss", 443)
                false => return None

fn ws_url_rest(url: String, scheme_start: Int, scheme: String, default_port: Int) -> Option(UrlParts)
    Int: n = url.len()
    Int: i = scheme_start
    Int: host_start = i
    loop
        match i >= n
            true => break
            false => ()
        Int: b = url.byte_at(i)
        match b == 58 or b == 47
            true  => break
            false =>
                i = i + 1
    String: host = url.substring(host_start, i)
    Int: port = default_port
    match i < n and url.byte_at(i) == 58
        true =>
            i = i + 1
            Int: port_start = i
            loop
                match i >= n
                    true => break
                    false => ()
                match core.bytes.is_digit(url.byte_at(i))
                    true  =>
                        i = i + 1
                    false => break
            match url.substring(port_start, i) as Int
                Ok(p: Int) =>
                    port = p
                Err(bad: String) => ()
        false => ()
    String: path = "/"
    match i < n and url.byte_at(i) == 47
        true  =>
            path = url.substring(i, n)
        false => ()
    return Some(UrlParts(scheme, host, port, path))

# ── Handshake nonce / masked frame encoding ─────────────────────────────

fn generate_ws_key() -> String
    Array(Byte): key_bytes = []
    Int: i = 0
    loop
        match i >= 16
            true => break
            false =>
                key_bytes.append(os.random.range(0, 255) as Byte)
                i = i + 1
    return crypto.encoding.to_base64(key_bytes)

fn generate_mask_key() -> Array(Byte)
    Array(Byte): k = []
    Int: i = 0
    loop
        match i >= 4
            true => break
            false =>
                k.append(os.random.range(0, 255) as Byte)
                i = i + 1
    return k

# Deterministic core (explicit mask_key) — kept separate from
# encode_frame_masked below so a unit test can assert exact wire bytes
# without depending on os.random. Always encodes FIN=1 (v1 never sends
# fragmented frames, matching net.websocket.encode_frame's own scope).
public fn encode_frame_masked_with_key(opcode: Int, payload: Array(Byte), mask_key: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    out.append((128 | (opcode & 15)) as Byte)
    Int: n = payload.len()
    match n <= 125
        true =>
            out.append((128 | n) as Byte)
        false =>
            match n <= 65535
                true =>
                    out.append((128 | 126) as Byte)
                    out = out.concat(core.binary.pack_u16(n))
                false =>
                    out.append((128 | 127) as Byte)
                    out = out.concat(core.binary.pack_u64(n))
    out = out.concat(mask_key)
    out = out.concat(net.websocket.apply_mask(payload, mask_key))
    return out

public fn encode_frame_masked(opcode: Int, payload: Array(Byte)) -> Array(Byte)
    return encode_frame_masked_with_key(opcode, payload, generate_mask_key())

# ── Handshake response reading (TCP + TLS twins) ────────────────────────
#
# net.http.parse_response_bytes assumes read-until-EOF/Content-Length
# framing — wrong for a 101 response, where the connection stays open for
# frames afterward. Follows the exact "accumulate via recv_bytes until
# net.http.find_header_end finds the boundary, keep the leftover bytes
# past it" idiom net.http_server.read_request already uses — a server
# can start pushing frames immediately after its 101 response, and a
# single recv_bytes(8192) call while scanning for the header terminator
# can capture both in one chunk.

fn read_handshake_response(conn: TcpConnection) -> Result(HandshakeResponse)
    Array(Byte): buf = []
    Int: sep = 0 - 1
    loop
        match sep >= 0
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(8192)
        match chunk.len() == 0
            true => break
            false =>
                buf = buf.concat(chunk)
        match net.http.find_header_end(buf)
            Some(p: Int) =>
                sep = p
            None => ()
    match sep < 0
        true => return Err(WsError("connection closed before handshake response was complete"))
        false =>
            Array(Byte): head_bytes = buf.copy(0, sep)
            Array(Byte): leftover = buf.copy(sep + 4, buf.len())
            Array(String): lines = core.strings.split(core.bytes.to_string(head_bytes), "\r\n")
            match lines.len() == 0
                true => return Err(WsError("empty handshake response"))
                false =>
                    match net.http.parse_status(lines.get(0))
                        None => return Err(WsError("malformed handshake status line"))
                        Some(status: Int) =>
                            Array(HttpHeader): headers = []
                            Int: i = 1
                            loop
                                match i >= lines.len()
                                    true => break
                                    false => ()
                                match net.http.parse_header_line(lines.get(i))
                                    Some(h: HttpHeader) => headers.append(h)
                                    None => ()
                                i = i + 1
                            return Ok(HandshakeResponse(status, headers, leftover))

fn read_handshake_response_tls(conn: TlsConnection) -> Result(HandshakeResponse)
    Array(Byte): buf = []
    Int: sep = 0 - 1
    loop
        match sep >= 0
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(8192)
        match chunk.len() == 0
            true => break
            false =>
                buf = buf.concat(chunk)
        match net.http.find_header_end(buf)
            Some(p: Int) =>
                sep = p
            None => ()
    match sep < 0
        true => return Err(WsError("connection closed before handshake response was complete"))
        false =>
            Array(Byte): head_bytes = buf.copy(0, sep)
            Array(Byte): leftover = buf.copy(sep + 4, buf.len())
            Array(String): lines = core.strings.split(core.bytes.to_string(head_bytes), "\r\n")
            match lines.len() == 0
                true => return Err(WsError("empty handshake response"))
                false =>
                    match net.http.parse_status(lines.get(0))
                        None => return Err(WsError("malformed handshake status line"))
                        Some(status: Int) =>
                            Array(HttpHeader): headers = []
                            Int: i = 1
                            loop
                                match i >= lines.len()
                                    true => break
                                    false => ()
                                match net.http.parse_header_line(lines.get(i))
                                    Some(h: HttpHeader) => headers.append(h)
                                    None => ()
                                i = i + 1
                            return Ok(HandshakeResponse(status, headers, leftover))

# ── Application-facing connection wrapper (TCP + TLS twins) ─────────────
#
# Same private-construct/close_sent shape as net.websocket's own
# WsConnection/WsConnectionTls, but reversed masking direction: incoming
# frames must be UNMASKED (a masked frame from a server is a protocol
# error, RFC 6455 §5.1), outgoing frames are masked via
# encode_frame_masked. read_buf holds any bytes read past the handshake
# response's header terminator in the same recv_bytes chunk (see
# read_handshake_response's own comment) — recv_exact drains it before
# calling conn.recv_bytes again, exactly once per connection (every
# subsequent recv_exact call requests exactly the bytes it needs, so
# read_buf is naturally empty forever after its first drain).
public interface WsClientConnection
    private construct
    TcpConnection: conn
    Bool: close_sent
    Array(Byte): read_buf

    sync fn recv_exact(n: Int) -> Result(Array(Byte))
        Array(Byte): result = []
        match read_buf.len() > 0
            true =>
                Int: take = read_buf.len()
                match take > n
                    true =>
                        take = n
                    false => ()
                result = read_buf.copy(0, take)
                read_buf = read_buf.copy(take, read_buf.len())
            false => ()
        loop
            match result.len() >= n
                true => break
                false => ()
            # Capped at 65536 bytes rather than the full remaining
            # `n - result.len()` — an O(n²) allocation-volume cliff for
            # a large `n` otherwise; see docs/status.md's write-up on
            # cluster.rpc.recv_exact, the sibling copy of this loop.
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

    sync fn read_frame() -> Result(WsFrame)
        Array(Byte): hdr2 = recv_exact(2) bail
        Int: b0 = hdr2.get(0) as Int
        Int: b1 = hdr2.get(1) as Int
        Bool: fin = (b0 & 128) != 0
        match (b0 & 112) != 0
            true => return Err(WsError("nonzero RSV bits (no extensions negotiated)"))
            false => ()
        Int: opcode = b0 & 15
        match (b1 & 128) != 0
            true => return Err(WsError("server frame masked (RFC 6455 5.1 protocol error)"))
            false => ()
        Int: len7 = b1 & 127
        Int: payload_len = len7
        match len7 == 126
            true =>
                Array(Byte): ext = recv_exact(2) bail
                payload_len = core.binary.unpack_u16(ext, 0)
            false =>
                match len7 == 127
                    true =>
                        Array(Byte): ext2 = recv_exact(8) bail
                        payload_len = core.binary.unpack_u64(ext2, 0)
                    false => ()
        match payload_len < 0
            true => return Err(WsError("invalid 64-bit payload length (high bit set)"))
            false => ()
        match payload_len > WS_MAX_FRAME_PAYLOAD_BYTES
            true => return Err(WsError("frame payload exceeds " + (WS_MAX_FRAME_PAYLOAD_BYTES as String) + " bytes"))
            false => ()
        Array(Byte): payload = recv_exact(payload_len) bail
        return Ok(WsFrame(fin, opcode, payload))

    sync fn send_close_frame(code: Int, reason: String) -> ()
        Array(Byte): body = core.binary.pack_u16(code).concat(core.bytes.from_string(reason))
        conn.send_bytes(encode_frame_masked(WS_OP_CLOSE, body))
        close_sent = true
        return ()

    public sync fn recv_message() -> Result(Option(WsMessage))
        Bool: frag_active = false
        Int: frag_opcode = 0
        Int: frag_count = 0
        Array(Byte): frag_buffer = []
        loop
            match read_frame()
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
                                            conn.send_bytes(encode_frame_masked(WS_OP_PONG, frame.payload))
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
        conn.send_bytes(encode_frame_masked(WS_OP_TEXT, core.bytes.from_string(text)))
        return Ok(())

    public sync fn send_binary(data: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame_masked(WS_OP_BINARY, data))
        return Ok(())

    public sync fn send_ping(payload: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame_masked(WS_OP_PING, payload))
        return Ok(())

    # Same bounded-wait mechanism as net.websocket.WsConnection.close() —
    # see that module's comment on its own close().
    public sync fn close(code: Int, reason: String) -> ()
        match close_sent
            true => ()
            false => send_close_frame(code, reason)
        conn.set_recv_timeout(net.websocket.WS_CLOSE_ECHO_TIMEOUT_MS)
        match read_frame()
            Ok(frame: WsFrame) => ()
            Err(e: WsError) => ()
        conn.close()
        return ()

public interface WsClientConnectionTls
    private construct
    TlsConnection: conn
    Bool: close_sent
    Array(Byte): read_buf

    sync fn recv_exact(n: Int) -> Result(Array(Byte))
        Array(Byte): result = []
        match read_buf.len() > 0
            true =>
                Int: take = read_buf.len()
                match take > n
                    true =>
                        take = n
                    false => ()
                result = read_buf.copy(0, take)
                read_buf = read_buf.copy(take, read_buf.len())
            false => ()
        loop
            match result.len() >= n
                true => break
                false => ()
            # Capped at 65536 bytes rather than the full remaining
            # `n - result.len()` — an O(n²) allocation-volume cliff for
            # a large `n` otherwise; see docs/status.md's write-up on
            # cluster.rpc.recv_exact, the sibling copy of this loop.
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

    sync fn read_frame() -> Result(WsFrame)
        Array(Byte): hdr2 = recv_exact(2) bail
        Int: b0 = hdr2.get(0) as Int
        Int: b1 = hdr2.get(1) as Int
        Bool: fin = (b0 & 128) != 0
        match (b0 & 112) != 0
            true => return Err(WsError("nonzero RSV bits (no extensions negotiated)"))
            false => ()
        Int: opcode = b0 & 15
        match (b1 & 128) != 0
            true => return Err(WsError("server frame masked (RFC 6455 5.1 protocol error)"))
            false => ()
        Int: len7 = b1 & 127
        Int: payload_len = len7
        match len7 == 126
            true =>
                Array(Byte): ext = recv_exact(2) bail
                payload_len = core.binary.unpack_u16(ext, 0)
            false =>
                match len7 == 127
                    true =>
                        Array(Byte): ext2 = recv_exact(8) bail
                        payload_len = core.binary.unpack_u64(ext2, 0)
                    false => ()
        match payload_len < 0
            true => return Err(WsError("invalid 64-bit payload length (high bit set)"))
            false => ()
        match payload_len > WS_MAX_FRAME_PAYLOAD_BYTES
            true => return Err(WsError("frame payload exceeds " + (WS_MAX_FRAME_PAYLOAD_BYTES as String) + " bytes"))
            false => ()
        Array(Byte): payload = recv_exact(payload_len) bail
        return Ok(WsFrame(fin, opcode, payload))

    sync fn send_close_frame(code: Int, reason: String) -> ()
        Array(Byte): body = core.binary.pack_u16(code).concat(core.bytes.from_string(reason))
        conn.send_bytes(encode_frame_masked(WS_OP_CLOSE, body))
        close_sent = true
        return ()

    public sync fn recv_message() -> Result(Option(WsMessage))
        Bool: frag_active = false
        Int: frag_opcode = 0
        Int: frag_count = 0
        Array(Byte): frag_buffer = []
        loop
            match read_frame()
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
                                            conn.send_bytes(encode_frame_masked(WS_OP_PONG, frame.payload))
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
        conn.send_bytes(encode_frame_masked(WS_OP_TEXT, core.bytes.from_string(text)))
        return Ok(())

    public sync fn send_binary(data: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame_masked(WS_OP_BINARY, data))
        return Ok(())

    public sync fn send_ping(payload: Array(Byte)) -> Result(())
        conn.send_bytes(encode_frame_masked(WS_OP_PING, payload))
        return Ok(())

    # Same bounded-wait mechanism as net.websocket.WsConnection.close() —
    # see that module's comment on its own close().
    public sync fn close(code: Int, reason: String) -> ()
        match close_sent
            true => ()
            false => send_close_frame(code, reason)
        conn.set_recv_timeout(net.websocket.WS_CLOSE_ECHO_TIMEOUT_MS)
        match read_frame()
            Ok(frame: WsFrame) => ()
            Err(e: WsError) => ()
        conn.close()
        return ()

# ── Connect ──────────────────────────────────────────────────────────────
#
# Sends the upgrade request, reads and validates the 101 response
# (status, and Sec-WebSocket-Accept independently recomputed via
# net.websocket.compute_accept_key against the key this function itself
# generated — never trusts the server's echo alone), and returns a
# ready-to-use client connection. On any failure the socket is closed
# before returning Err — a caller never has to remember to clean up a
# half-established connection.
public fn connect_ws(url: String) -> Result(WsClientConnection)
    match parse_ws_url(url)
        None => return Err(WsError("invalid ws:// URL: " + url))
        Some(parts: UrlParts) =>
            match parts.scheme == "wss"
                true => return Err(WsError("use connect_wss() for a wss:// URL"))
                false =>
                    TcpConnection: conn = net.tcp.connect(parts.host, parts.port) bail fn(e: NetError) => WsError("connect failed: " + e.message)
                    String: key = generate_ws_key()
                    String: req = "GET " + parts.path + " HTTP/1.1\r\nHost: " + parts.host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
                    conn.send_bytes(core.bytes.from_string(req))
                    match read_handshake_response(conn)
                        Err(e: WsError) =>
                            conn.close()
                            return Err(e)
                        Ok(hr: HandshakeResponse) =>
                            match hr.status == 101
                                false =>
                                    conn.close()
                                    return Err(WsError("handshake failed: server returned status " + (hr.status as String)))
                                true =>
                                    match net.http_server.find_header(hr.headers, "Sec-WebSocket-Accept")
                                        None =>
                                            conn.close()
                                            return Err(WsError("missing Sec-WebSocket-Accept header"))
                                        Some(accept_val: String) =>
                                            match accept_val == net.websocket.compute_accept_key(key)
                                                false =>
                                                    conn.close()
                                                    return Err(WsError("Sec-WebSocket-Accept mismatch"))
                                                true =>
                                                    return Ok(WsClientConnection(conn, false, hr.leftover))

public fn connect_wss(url: String) -> Result(WsClientConnectionTls)
    match parse_ws_url(url)
        None => return Err(WsError("invalid wss:// URL: " + url))
        Some(parts: UrlParts) =>
            match parts.scheme == "ws"
                true => return Err(WsError("use connect_ws() for a ws:// URL"))
                false =>
                    TlsConnection: conn = net.tls.connect_client(parts.host, parts.port) bail fn(e: NetError) => WsError("connect failed: " + e.message)
                    String: key = generate_ws_key()
                    String: req = "GET " + parts.path + " HTTP/1.1\r\nHost: " + parts.host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: " + key + "\r\nSec-WebSocket-Version: 13\r\n\r\n"
                    conn.send_bytes(core.bytes.from_string(req))
                    match read_handshake_response_tls(conn)
                        Err(e: WsError) =>
                            conn.close()
                            return Err(e)
                        Ok(hr: HandshakeResponse) =>
                            match hr.status == 101
                                false =>
                                    conn.close()
                                    return Err(WsError("handshake failed: server returned status " + (hr.status as String)))
                                true =>
                                    match net.http_server.find_header(hr.headers, "Sec-WebSocket-Accept")
                                        None =>
                                            conn.close()
                                            return Err(WsError("missing Sec-WebSocket-Accept header"))
                                        Some(accept_val: String) =>
                                            match accept_val == net.websocket.compute_accept_key(key)
                                                false =>
                                                    conn.close()
                                                    return Err(WsError("Sec-WebSocket-Accept mismatch"))
                                                true =>
                                                    return Ok(WsClientConnectionTls(conn, false, hr.leftover))
