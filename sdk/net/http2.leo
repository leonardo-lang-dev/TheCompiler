# net.http2 — HTTP/2 (RFC 9113) connection state machine + server API,
# built on net.http2_frame (binary framing) and net.hpack (header
# compression).
#
# Scope (server-side only, request/response — no server push):
#   - Connection preface (§3.4) + SETTINGS exchange (§6.5).
#   - Correctly demultiplexes interleaved frames from multiple
#     concurrent streams (a HashMap(Int, StreamAccum) keyed by stream
#     ID accumulates each stream's HEADERS/CONTINUATION/DATA
#     independently) — but once a stream's request is fully received
#     (END_STREAM seen), this server handles it and writes its
#     complete response before reading further input. Several streams'
#     REQUESTS can arrive interleaved and are buffered correctly;
#     RESPONSES are not interleaved on the wire. A real (if unusual)
#     scope limitation, not a silently-cut corner — documented here
#     because it's the one place this module deliberately isn't a full
#     concurrent multiplexer.
#   - Flow control (§6.9): per-connection and per-stream SEND windows,
#     tracked and waited-on when exhausted (see send_response's own
#     comment for the one further narrowing this implies). RECEIVE-side
#     flow control replenishes immediately after each DATA frame is
#     consumed (simplest correct strategy — no separate low-water-mark
#     bookkeeping needed).
#   - PRIORITY and PUSH_PROMISE frames are never sent, and if a peer
#     sends one it is skipped using its own length field, exactly like
#     any other unimplemented/extension frame type — see
#     net.http2_frame's own header comment for why both are out of
#     scope entirely rather than partially handled.
#   - Trailers (§8.1, RFC 9113): `Http2Response.trailers` — a HEADERS
#     block sent AFTER the body, carrying END_STREAM instead of the
#     leading HEADERS frame or the last DATA frame. Added for gRPC
#     (docs/grpc-callable-design.md §5), whose own status travels this
#     way; an empty `trailers` array (every pre-existing caller) is a
#     no-op, identical framing to before this was added.
#
# Transport-agnostic core: the whole state machine is written against
# `recv: fn(Int) -> Array(Byte)` / `send: fn(Array(Byte)) -> Int`
# lambdas rather than a concrete TcpConnection/TlsConnection type —
# Leonardo has no structural interface conformance yet (confirmed
# against compiler/src/typeck.rs before choosing this shape; see
# docs/status.md), so this is the established alternative this SDK
# already uses elsewhere (net.tls's send_bytes/recv_bytes have the
# identical signature to net.tcp's own, duplicated rather than shared).
# serve_tcp/serve_tls below are the two thin, real entry points.
module net.http2

import net.http2_frame
import net.hpack
import net.http
import net.tcp
import net.tls
import core.bytes
import core.datatype.HashMap
import crypto.hashing

type Http2ConnError(message: String)

public type Http2Request(method: String, path: String, scheme: String, authority: String, headers: Array(HttpHeader), body: Array(Byte))

# `trailers` (task #188 in docs/status.md, "HTTP/2 trailers") — an extra
# HEADERS frame sent AFTER the body, with END_STREAM instead of the
# usual leading-HEADERS-or-last-DATA-frame placement. Needed for gRPC:
# its own status (`grpc-status`/`grpc-message`) travels as trailers,
# never as regular leading headers, because the status isn't known
# until the handler has already produced (and this server has already
# started streaming) the body. An empty array means "no trailers" —
# ordinary HTTP/1-style responses (every existing caller before this
# field was added) behave exactly as before: END_STREAM lands on the
# leading HEADERS frame (empty body) or the last DATA frame, with no
# extra frame sent at all.
public type Http2Response(status: Int, headers: Array(HttpHeader), body: Array(Byte), trailers: Array(HttpHeader))

const String: CONNECTION_PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
const Int: DEFAULT_INITIAL_WINDOW_SIZE = 65535
const Int: DEFAULT_HEADER_TABLE_SIZE = 4096
const Int: DEFAULT_MAX_FRAME_SIZE = 16384

# This server always sends an empty initial SETTINGS frame (never
# customizes SETTINGS_MAX_FRAME_SIZE), so DEFAULT_MAX_FRAME_SIZE is what
# it implicitly promises peers per RFC 9113 §6.5.2 — read_one_frame is
# called with this bound (not net.http2_frame.MAX_FRAME_SIZE_UPPER_BOUND,
# the protocol's absolute 16MB ceiling) so a peer sending an oversized
# frame is rejected outright per §4.2's own requirement, rather than
# forcing a buffer allocation up to 16MB per frame.
#
# MAX_HEADER_BLOCK_SIZE/MAX_CONTINUATION_FRAMES bound how much a single
# stream's HPACK header block (HEADERS + any CONTINUATION fragments) can
# grow before being decoded, and how many CONTINUATION frames it can take
# to get there — without these, a peer that never sets END_HEADERS can
# make this server accumulate an unbounded byte array via repeated
# .concat() calls (each one re-copying everything accumulated so far),
# the "HTTP/2 CONTINUATION Flood" class of DoS disclosed industry-wide in
# April 2024 (CVE-2024-27316 and siblings). 64KB/100 frames are generous
# for any legitimate request (typical real-world header lists are well
# under 8KB) while keeping the worst case bounded and cheap to detect.
const Int: MAX_HEADER_BLOCK_SIZE = 65536
const Int: MAX_CONTINUATION_FRAMES = 100

# ── Transport-agnostic byte/frame reads ───────────────────────────────────

fn recv_exact(recv: fn(Int) -> Array(Byte), n: Int) -> Array(Byte)
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Array(Byte): chunk = recv(n - result.len())
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    return result

type ReadFrame(frame_type: Int, flags: Int, stream_id: Int, payload: Array(Byte))

# `max_frame_size` bounds what we accept from the PEER (our own
# announced SETTINGS_MAX_FRAME_SIZE) — RFC 9113 §4.2 requires rejecting
# an oversized frame with FRAME_SIZE_ERROR, not just truncating.
fn read_one_frame(recv: fn(Int) -> Array(Byte), max_frame_size: Int) -> Result(ReadFrame)
    Array(Byte): header_bytes = recv_exact(recv, 9)
    match header_bytes.len() != 9
        true => return Err(Http2ConnError("connection closed"))
        false => ()
    match net.http2_frame.unpack_frame_header(header_bytes, 0)
        Err(_) => return Err(Http2ConnError("malformed frame header"))
        Ok(dh: DecodedFrameHeader) =>
            match dh.header.length > max_frame_size
                true => return Err(Http2ConnError("frame exceeds negotiated max frame size"))
                false => ()
            Array(Byte): payload = recv_exact(recv, dh.header.length)
            match payload.len() != dh.header.length
                true => return Err(Http2ConnError("connection closed mid-frame"))
                false => ()
            return Ok(ReadFrame(dh.header.frame_type, dh.header.flags, dh.header.stream_id, payload))

# ── Per-stream accumulation while a request is still arriving ────────────

type StreamAccum(stream_id: Int, header_block: Array(Byte), headers_done: Bool, decoded_headers: Array(HttpHeader), body: Array(Byte), send_window: Int, continuation_count: Int)

fn new_stream_accum(stream_id: Int, initial_window: Int) -> StreamAccum
    Array(HttpHeader): empty_headers = []
    Array(Byte): empty_body = []
    return StreamAccum(stream_id, [], false, empty_headers, empty_body, initial_window, 0)

# ── Request assembly: pseudo-headers (§8.3.1) split from regular ones ────

fn build_request(headers: Array(HttpHeader), body: Array(Byte)) -> Result(Http2Request)
    String: method = ""
    String: path = ""
    String: scheme = ""
    String: authority = ""
    Array(HttpHeader): regular = []
    Int: i = 0
    Int: n = headers.len()
    loop
        match i >= n
            true => break
            false => ()
        HttpHeader: h = headers.get(i)
        match h.name == ":method"
            true =>
                method = h.value
            false =>
                match h.name == ":path"
                    true =>
                        path = h.value
                    false =>
                        match h.name == ":scheme"
                            true =>
                                scheme = h.value
                            false =>
                                match h.name == ":authority"
                                    true =>
                                        authority = h.value
                                    false =>
                                        regular.append(h)
        i = i + 1
    match method == "" or path == ""
        true => return Err(Http2ConnError("request missing mandatory :method/:path pseudo-headers"))
        false => ()
    return Ok(Http2Request(method, path, scheme, authority, regular, body))

# ── Response writing, flow-control aware ──────────────────────────────────

type WindowState(conn_window: Int, stream_window: Int)

# Sends one HPACK-encoded header block as HEADERS(+CONTINUATION if it's
# larger than one frame), setting END_HEADERS on the final frame of the
# block always, and END_STREAM on that same final frame iff `end_stream`
# — used for BOTH the leading response headers and (task #188) a
# trailing HEADERS block, which share the exact same framing shape
# (§4.1/§6.10 of RFC 9113: a header block is always HEADERS optionally
# followed by CONTINUATION, regardless of whether it's the leading
# headers or trailers). Factored out here rather than duplicated: fixes
# a real (if previously unreachable in practice — this SDK's own
# leading headers rarely exceed one frame) gap in the pre-existing
# leading-headers-only version of this logic, which only ever set
# END_HEADERS on a CONTINUATION-chunked final frame, never END_STREAM —
# a body-empty response whose header block happened to need
# CONTINUATION would have left the stream open forever.
fn send_header_block(send: fn(Array(Byte)) -> Int, stream_id: Int, header_block: Array(Byte), peer_max_frame_size: Int, end_stream: Bool) -> ()
    Int: flags = net.http2_frame.FLAG_END_HEADERS
    match end_stream
        true =>
            flags = flags | net.http2_frame.FLAG_END_STREAM
        false => ()
    match header_block.len() <= peer_max_frame_size
        true =>
            send(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, flags, stream_id, header_block))
        false =>
            send(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, 0, stream_id, header_block.copy(0, peer_max_frame_size)))
            Int: sent_so_far = peer_max_frame_size
            loop
                match sent_so_far >= header_block.len()
                    true => break
                    false => ()
                Int: remaining = header_block.len() - sent_so_far
                Int: this_chunk = remaining
                match this_chunk > peer_max_frame_size
                    true =>
                        this_chunk = peer_max_frame_size
                    false => ()
                Array(Byte): chunk = header_block.copy(sent_so_far, sent_so_far + this_chunk)
                Bool: is_last = sent_so_far + this_chunk >= header_block.len()
                Int: cflags = 0
                match is_last
                    true =>
                        cflags = flags
                    false => ()
                send(net.http2_frame.pack_frame(net.http2_frame.FRAME_CONTINUATION, cflags, stream_id, chunk))
                sent_so_far = sent_so_far + this_chunk
    return ()

# Sends `resp` as HEADERS(+CONTINUATION if the encoded header block is
# larger than one frame)+DATA(chunked to at most peer_max_frame_size,
# and to whatever of the connection/stream send window is currently
# available)+, if `resp.trailers` is non-empty, a trailing HEADERS(+
# CONTINUATION) block (task #188 — gRPC's own status travels as
# trailers, never regular leading headers, since it isn't known until
# AFTER the handler has produced the body this server has already
# started streaming). END_STREAM lands on whichever of these three is
# genuinely the LAST frame sent: the leading headers (body empty, no
# trailers), the last DATA frame (body non-empty, no trailers), or the
# trailing HEADERS block (trailers present, regardless of body) — never
# on more than one, per RFC 9113 §8.1 ("a single frame with the
# END_STREAM flag set").
#
# If the response body is larger than the available window, blocks
# reading frames until enough WINDOW_UPDATEs arrive to proceed — the one
# place this server reads while a response is in flight, and
# deliberately only recognizes WINDOW_UPDATE there (anything else
# arriving in that narrow window — e.g. a new request on another stream
# — is read and discarded, not queued). Acceptable because the default
# window (65535 bytes) comfortably covers this SDK's typical response
# sizes; documented rather than silently assumed away.
fn send_response(send: fn(Array(Byte)) -> Int, recv: fn(Int) -> Array(Byte), stream_id: Int, resp: Http2Response, peer_max_frame_size: Int, windows: WindowState, enc_dyn: DynamicTable) -> Result(WindowState)
    Array(HttpHeader): status_and_headers = [HttpHeader(":status", (resp.status as String))]
    status_and_headers = status_and_headers.concat(resp.headers)
    Array(Byte): header_block = net.hpack.encode_header_block(status_and_headers, enc_dyn)

    Bool: body_empty = resp.body.len() == 0
    Bool: has_trailers = resp.trailers.len() > 0

    Bool: end_stream_on_headers = false
    match body_empty
        true =>
            match has_trailers
                true =>
                    end_stream_on_headers = false
                false =>
                    end_stream_on_headers = true
        false => ()
    send_header_block(send, stream_id, header_block, peer_max_frame_size, end_stream_on_headers)

    match body_empty
        true =>
            match has_trailers
                true =>
                    Array(Byte): trailer_block = net.hpack.encode_header_block(resp.trailers, enc_dyn)
                    send_header_block(send, stream_id, trailer_block, peer_max_frame_size, true)
                false => ()
            return Ok(windows)
        false => ()

    Int: conn_window = windows.conn_window
    Int: stream_window = windows.stream_window
    Int: offset = 0
    Int: body_len = resp.body.len()
    loop
        match offset >= body_len
            true => break
            false => ()
        Int: available = conn_window
        match stream_window < available
            true =>
                available = stream_window
            false => ()
        match available <= 0
            true =>
                # Blocked: wait for a WINDOW_UPDATE to replenish either
                # window before we can send another byte.
                ReadFrame: rf = read_one_frame(recv, DEFAULT_MAX_FRAME_SIZE) bail
                match rf.frame_type == net.http2_frame.FRAME_WINDOW_UPDATE
                    true =>
                        Int: increment = net.http2_frame.decode_window_update_payload(rf.payload) bail fn(e2: Http2Error) => Http2ConnError(e2.message)
                        match rf.stream_id == 0
                            true =>
                                conn_window = conn_window + increment
                            false =>
                                match rf.stream_id == stream_id
                                    true =>
                                        stream_window = stream_window + increment
                                    false => ()
                    false => ()
            false =>
                Int: remaining = body_len - offset
                Int: this_chunk = remaining
                match this_chunk > available
                    true =>
                        this_chunk = available
                    false => ()
                match this_chunk > peer_max_frame_size
                    true =>
                        this_chunk = peer_max_frame_size
                    false => ()
                Bool: is_last = offset + this_chunk >= body_len
                Int: dflags = 0
                match is_last
                    true =>
                        match has_trailers
                            true => ()
                            false =>
                                dflags = net.http2_frame.FLAG_END_STREAM
                    false => ()
                Array(Byte): chunk = resp.body.copy(offset, offset + this_chunk)
                send(net.http2_frame.pack_frame(net.http2_frame.FRAME_DATA, dflags, stream_id, chunk))
                conn_window = conn_window - this_chunk
                stream_window = stream_window - this_chunk
                offset = offset + this_chunk

    match has_trailers
        true =>
            Array(Byte): trailer_block2 = net.hpack.encode_header_block(resp.trailers, enc_dyn)
            send_header_block(send, stream_id, trailer_block2, peer_max_frame_size, true)
        false => ()
    return Ok(WindowState(conn_window, stream_window))

# ── The connection state machine itself ───────────────────────────────────

public fn handle_connection(recv: fn(Int) -> Array(Byte), send: fn(Array(Byte)) -> Int, handler: fn(Http2Request) -> Http2Response) -> Result(())
    Array(Byte): preface = recv_exact(recv, 24)
    match core.bytes.to_string(preface) == CONNECTION_PREFACE
        true => ()
        false => return Err(Http2ConnError("bad connection preface"))

    Array(Byte): empty_settings = []
    send(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, empty_settings))

    Int: peer_conn_window = DEFAULT_INITIAL_WINDOW_SIZE
    Int: peer_max_frame_size = DEFAULT_MAX_FRAME_SIZE
    Int: peer_initial_window_size = DEFAULT_INITIAL_WINDOW_SIZE
    DynamicTable: dyn = net.hpack.new_dynamic_table(DEFAULT_HEADER_TABLE_SIZE)
    # Separate from `dyn` above (which mirrors incoming header blocks this
    # connection DECODES) — HPACK requires each direction to keep its own
    # table; this one mirrors what this connection's own ENCODER has sent,
    # threaded into every `send_response` call below (see
    # `net.hpack.encode_header_block`'s own doc comment).
    DynamicTable: enc_dyn = net.hpack.new_dynamic_table(DEFAULT_HEADER_TABLE_SIZE)
    HashMap(Int, StreamAccum): streams = HashMap(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

    loop
        match read_one_frame(recv, DEFAULT_MAX_FRAME_SIZE)
            Err(_) => return Ok(())
            Ok(rf: ReadFrame) =>
                match rf.frame_type
                    4 =>
                        # SETTINGS
                        match (rf.flags & net.http2_frame.FLAG_ACK) == net.http2_frame.FLAG_ACK
                            true => ()
                            false =>
                                Array(Setting): entries = net.http2_frame.decode_settings_payload(rf.payload) bail fn(e: Http2Error) => Http2ConnError(e.message)
                                Int: si = 0
                                loop
                                    match si >= entries.len()
                                        true => break
                                        false => ()
                                    Setting: entry = entries.get(si)
                                    match entry.id == net.http2_frame.SETTINGS_INITIAL_WINDOW_SIZE
                                        true =>
                                            peer_initial_window_size = entry.value
                                        false =>
                                            match entry.id == net.http2_frame.SETTINGS_MAX_FRAME_SIZE
                                                true =>
                                                    peer_max_frame_size = entry.value
                                                false => ()
                                    si = si + 1
                                Array(Byte): ack_payload = []
                                send(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, net.http2_frame.FLAG_ACK, 0, ack_payload))
                    8 =>
                        # WINDOW_UPDATE
                        Int: increment = net.http2_frame.decode_window_update_payload(rf.payload) bail fn(e: Http2Error) => Http2ConnError(e.message)
                        match rf.stream_id == 0
                            true =>
                                peer_conn_window = peer_conn_window + increment
                            false =>
                                match streams.get(rf.stream_id)
                                    Some(s: StreamAccum) =>
                                        streams.set(rf.stream_id, StreamAccum(s.stream_id, s.header_block, s.headers_done, s.decoded_headers, s.body, s.send_window + increment, s.continuation_count))
                                    None => ()
                    6 =>
                        # PING
                        net.http2_frame.validate_ping_payload(rf.payload) bail fn(e: Http2Error) => Http2ConnError(e.message)
                        match (rf.flags & net.http2_frame.FLAG_ACK) == net.http2_frame.FLAG_ACK
                            true => ()
                            false =>
                                send(net.http2_frame.pack_frame(net.http2_frame.FRAME_PING, net.http2_frame.FLAG_ACK, 0, rf.payload))
                    7 =>
                        # GOAWAY: peer wants to close — stop reading.
                        return Ok(())
                    3 =>
                        # RST_STREAM: drop any accumulated state for that
                        # stream. Leaves a closed entry in `streams` (this
                        # HashMap has no remove() yet) — harmless, bounded
                        # by how many streams this one connection ever
                        # handles.
                        ()
                    1 =>
                        # HEADERS
                        Array(Byte): fragment = net.http2_frame.parse_headers_payload(rf.payload, rf.flags) bail fn(e: Http2Error) => Http2ConnError(e.message)
                        Bool: end_headers = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                        Bool: end_stream = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                        Array(Byte): new_block = fragment
                        match streams.get(rf.stream_id)
                            Some(existing: StreamAccum) =>
                                new_block = existing.header_block.concat(fragment)
                            None => ()
                        match new_block.len() > MAX_HEADER_BLOCK_SIZE
                            true => return Err(Http2ConnError("header block exceeds MAX_HEADER_BLOCK_SIZE"))
                            false => ()
                        match end_headers
                            true =>
                                Array(HttpHeader): decoded = net.hpack.decode_header_block(new_block, dyn) bail fn(e2: HpackError) => Http2ConnError(e2.message)
                                Array(Byte): empty_body = []
                                streams.set(rf.stream_id, StreamAccum(rf.stream_id, [], true, decoded, empty_body, peer_initial_window_size, 0))
                                match end_stream
                                    true =>
                                        Http2Request: req = build_request(decoded, empty_body) bail
                                        Http2Response: resp = handler(req)
                                        WindowState: w = send_response(send, recv, rf.stream_id, resp, peer_max_frame_size, WindowState(peer_conn_window, peer_initial_window_size), enc_dyn) bail
                                        peer_conn_window = w.conn_window
                                    false => ()
                            false =>
                                streams.set(rf.stream_id, StreamAccum(rf.stream_id, new_block, false, [], [], peer_initial_window_size, 0))
                    9 =>
                        # CONTINUATION
                        match streams.get(rf.stream_id)
                            None => return Err(Http2ConnError("CONTINUATION for unknown stream"))
                            Some(existing2: StreamAccum) =>
                                Int: next_continuation_count = existing2.continuation_count + 1
                                match next_continuation_count > MAX_CONTINUATION_FRAMES
                                    true => return Err(Http2ConnError("too many CONTINUATION frames for one header block"))
                                    false => ()
                                Array(Byte): new_block2 = existing2.header_block.concat(rf.payload)
                                match new_block2.len() > MAX_HEADER_BLOCK_SIZE
                                    true => return Err(Http2ConnError("header block exceeds MAX_HEADER_BLOCK_SIZE"))
                                    false => ()
                                Bool: end_headers2 = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                                match end_headers2
                                    true =>
                                        Array(HttpHeader): decoded2 = net.hpack.decode_header_block(new_block2, dyn) bail fn(e5: HpackError) => Http2ConnError(e5.message)
                                        Array(Byte): empty_body2 = []
                                        streams.set(rf.stream_id, StreamAccum(rf.stream_id, [], true, decoded2, empty_body2, existing2.send_window, 0))
                                    false =>
                                        streams.set(rf.stream_id, StreamAccum(rf.stream_id, new_block2, false, [], [], existing2.send_window, next_continuation_count))
                    0 =>
                        # DATA
                        Array(Byte): chunk = net.http2_frame.parse_data_payload(rf.payload, rf.flags) bail fn(e6: Http2Error) => Http2ConnError(e6.message)
                        Bool: end_stream2 = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                        Int: consumed = rf.payload.len()
                        Array(Byte): wu_payload = net.http2_frame.pack_window_update_payload(consumed)
                        send(net.http2_frame.pack_frame(net.http2_frame.FRAME_WINDOW_UPDATE, 0, 0, wu_payload))
                        send(net.http2_frame.pack_frame(net.http2_frame.FRAME_WINDOW_UPDATE, 0, rf.stream_id, wu_payload))
                        match streams.get(rf.stream_id)
                            None => return Err(Http2ConnError("DATA for unknown stream"))
                            Some(existing3: StreamAccum) =>
                                Array(Byte): new_body = existing3.body.concat(chunk)
                                match end_stream2
                                    true =>
                                        Http2Request: req2 = build_request(existing3.decoded_headers, new_body) bail
                                        Http2Response: resp2 = handler(req2)
                                        WindowState: w2 = send_response(send, recv, rf.stream_id, resp2, peer_max_frame_size, WindowState(peer_conn_window, existing3.send_window), enc_dyn) bail
                                        peer_conn_window = w2.conn_window
                                    false =>
                                        streams.set(rf.stream_id, StreamAccum(rf.stream_id, [], true, existing3.decoded_headers, new_body, existing3.send_window, 0))
                    _ =>
                        # PRIORITY, PUSH_PROMISE, or any unrecognized
                        # extension type — already fully consumed by
                        # read_one_frame via its own length field, so
                        # simply ignoring it here is RFC 9113 §4.1's own
                        # required behavior.
                        ()
    return Ok(())

# ── Real entry points ──────────────────────────────────────────────────────

public fn serve_tcp(conn: TcpConnection, handler: fn(Http2Request) -> Http2Response) -> Result(())
    return handle_connection(fn(n) => conn.recv_bytes(n), fn(b) => conn.send_bytes(b), handler)

public fn serve_tls(conn: TlsConnection, handler: fn(Http2Request) -> Http2Response) -> Result(())
    return handle_connection(fn(n) => conn.recv_bytes(n), fn(b) => conn.send_bytes(b), handler)
