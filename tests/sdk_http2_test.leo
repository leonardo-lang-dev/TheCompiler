# sdk_http2_test.leo — end-to-end coverage for net.http2 (RFC 9113),
# entirely self-contained (no curl dependency, unlike the manual
# validation this module was also checked against — see docs/status.md:
# real curl/nghttp2 round-tripped GET, POST with a small body, and a
# 100,000-byte POST/response body that genuinely exercised the
# blocked-on-WINDOW_UPDATE flow-control path, plus a real TLS+ALPN
# negotiation via curl --http2 --cacert).
#
# The client side here is a SECOND, independently-written HTTP/2 client
# (built directly on the same net.hpack/net.http2_frame primitives
# net.http2 itself uses, but with its own separate read-loop code, not
# net.http2's) — deliberately not reusing net.http2's own connection
# state machine to read its own encoder's output back, the same
# "independent verification, not just self-consistency" discipline
# tests/sdk_webpush_test.leo already established for RFC 8291.
#
# Scope note: this minimal test client never sends WINDOW_UPDATE frames
# back to the server, so it never proves the server's send-side flow-
# control wait-and-resume path — that path IS proven, just via the
# manual curl validation above, not by this automated suite. Test
# response bodies here stay well under the 65535-byte default window so
# the server never actually blocks waiting for one.
module tests.sdk_http2_test

import net.tcp
import net.http2
import net.http2_frame
import net.hpack
import net.http
import core.bytes
import crypto.encoding
import core.testing

const Int: PORT = 58420

type Http2TestError(message: String)

# ── Server side ────────────────────────────────────────────────────────────

fn test_handler(req: Http2Request) -> Http2Response
    match req.path == "/echo"
        true =>
            return Http2Response(200, [HttpHeader("content-type", "text/plain")], req.body, [])
        false =>
            match req.path == "/status/404"
                true =>
                    Array(Byte): empty_body = []
                    return Http2Response(404, [], empty_body, [])
                false =>
                    match req.path == "/trailers"
                        true =>
                            # task #188: gRPC-style trailers sent AFTER a
                            # non-empty body, as their own HEADERS frame —
                            # the DATA frame carrying the body must NOT
                            # itself carry END_STREAM in this case.
                            Array(HttpHeader): trls = [HttpHeader("grpc-status", "0"), HttpHeader("grpc-message", "OK")]
                            return Http2Response(200, [HttpHeader("content-type", "application/grpc")], core.bytes.from_string("trailed body"), trls)
                        false =>
                            match req.path == "/trailers-empty-body"
                                true =>
                                    # Trailers with NO body at all: the
                                    # trailing HEADERS frame must still be
                                    # sent (END_STREAM can't land on the
                                    # leading HEADERS here, since trailers
                                    # are present).
                                    Array(Byte): eb = []
                                    Array(HttpHeader): trls2 = [HttpHeader("grpc-status", "0")]
                                    return Http2Response(200, [], eb, trls2)
                                false =>
                                    return Http2Response(200, [HttpHeader("content-type", "text/plain"), HttpHeader("x-method", req.method)], core.bytes.from_string("hello h2"), [])

future fn handle_one(conn: TcpConnection) -> ()
    Result(()): r = net.http2.serve_tcp(conn, test_handler)
    conn.close()
    return ()

future fn accept_loop(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn: TcpConnection) =>
                Promise(()): handled = handle_one(conn)
            Err(_) => ()
        i = i + 1
    return ()

# ── Client side: a second, independent minimal HTTP/2 client ─────────────

type H2ClientResponse(status: Int, headers: Array(HttpHeader), body: Array(Byte))
type TestReadFrame(frame_type: Int, flags: Int, stream_id: Int, payload: Array(Byte))

fn recv_exact_test(conn: TcpConnection, n: Int) -> Array(Byte)
    Array(Byte): result = []
    loop
        match result.len() >= n
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(n - result.len())
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    return result

fn read_frame_from_conn(conn: TcpConnection) -> Result(TestReadFrame)
    Array(Byte): header_bytes = recv_exact_test(conn, 9)
    match header_bytes.len() != 9
        true => return Err(Http2TestError("connection closed reading frame header"))
        false => ()
    match net.http2_frame.unpack_frame_header(header_bytes, 0)
        Err(e: Http2Error) => return Err(Http2TestError(e.message))
        Ok(dh: DecodedFrameHeader) =>
            Array(Byte): payload = recv_exact_test(conn, dh.header.length)
            match payload.len() != dh.header.length
                true => return Err(Http2TestError("connection closed mid-frame"))
                false => ()
            return Ok(TestReadFrame(dh.header.frame_type, dh.header.flags, dh.header.stream_id, payload))

fn h2c_request(host: String, port: Int, method: String, path: String, body: Array(Byte)) -> Result(H2ClientResponse)
    match net.tcp.connect(host, port)
        Err(e: NetError) => return Err(Http2TestError("connect failed: " + e.message))
        Ok(conn: TcpConnection) =>
            Array(Byte): preface = core.bytes.from_string("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
            conn.send_bytes(preface)
            Array(Byte): empty_settings = []
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, empty_settings))

            Array(HttpHeader): req_headers = [HttpHeader(":method", method), HttpHeader(":scheme", "http"), HttpHeader(":authority", host + ":" + (port as String)), HttpHeader(":path", path)]
            DynamicTable: req_enc_dyn = net.hpack.new_dynamic_table(4096)
            Array(Byte): header_block = net.hpack.encode_header_block(req_headers, req_enc_dyn)
            Bool: has_body = body.len() > 0
            Int: hflags = net.http2_frame.FLAG_END_HEADERS
            match has_body
                false =>
                    hflags = hflags | net.http2_frame.FLAG_END_STREAM
                true => ()
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, hflags, 1, header_block))
            match has_body
                true =>
                    # net.http2's server now enforces its own advertised
                    # SETTINGS_MAX_FRAME_SIZE (16384) against incoming
                    # frames per RFC 9113 §4.2 — a real client chunks a
                    # larger body across multiple DATA frames rather than
                    # sending it all in one, so this test client does too.
                    Int: sent_so_far = 0
                    Int: body_len = body.len()
                    loop
                        match sent_so_far >= body_len
                            true => break
                            false => ()
                        Int: remaining = body_len - sent_so_far
                        Int: this_chunk = remaining
                        match this_chunk > net.http2_frame.DEFAULT_MAX_FRAME_SIZE
                            true =>
                                this_chunk = net.http2_frame.DEFAULT_MAX_FRAME_SIZE
                            false => ()
                        Bool: is_last = sent_so_far + this_chunk >= body_len
                        Int: dflags = 0
                        match is_last
                            true =>
                                dflags = net.http2_frame.FLAG_END_STREAM
                            false => ()
                        Array(Byte): chunk = body.copy(sent_so_far, sent_so_far + this_chunk)
                        conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_DATA, dflags, 1, chunk))
                        sent_so_far = sent_so_far + this_chunk
                false => ()

            DynamicTable: dyn = net.hpack.new_dynamic_table(4096)
            Array(Byte): resp_header_block = []
            Array(Byte): resp_body = []
            Int: resp_status = 0
            Array(HttpHeader): resp_headers = []
            Bool: resp_done = false

            loop
                match resp_done
                    true => break
                    false => ()
                match read_frame_from_conn(conn)
                    Err(e2: Http2TestError) => return Err(e2)
                    Ok(rf: TestReadFrame) =>
                        match rf.frame_type
                            4 =>
                                match (rf.flags & net.http2_frame.FLAG_ACK) == net.http2_frame.FLAG_ACK
                                    true => ()
                                    false =>
                                        Array(Byte): ack = []
                                        conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, net.http2_frame.FLAG_ACK, 0, ack))
                            1 =>
                                match net.http2_frame.parse_headers_payload(rf.payload, rf.flags)
                                    Err(e3: Http2Error) => return Err(Http2TestError(e3.message))
                                    Ok(fragment: Array(Byte)) =>
                                        resp_header_block = resp_header_block.concat(fragment)
                                        Bool: end_headers = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                                        match end_headers
                                            true =>
                                                Array(Byte): this_block = resp_header_block
                                                resp_header_block = []
                                                match net.hpack.decode_header_block(this_block, dyn)
                                                    Err(e4: HpackError) => return Err(Http2TestError(e4.message))
                                                    Ok(decoded: Array(HttpHeader)) =>
                                                        Int: di = 0
                                                        loop
                                                            match di >= decoded.len()
                                                                true => break
                                                                false => ()
                                                            HttpHeader: dh2 = decoded.get(di)
                                                            match dh2.name == ":status"
                                                                true =>
                                                                    match dh2.value as Int
                                                                        Ok(sv: Int) =>
                                                                            resp_status = sv
                                                                        Err(_) => ()
                                                                false =>
                                                                    resp_headers.append(dh2)
                                                            di = di + 1
                                                        Bool: end_stream = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                                                        match end_stream
                                                            true =>
                                                                resp_done = true
                                                            false => ()
                                            false => ()
                            9 =>
                                resp_header_block = resp_header_block.concat(rf.payload)
                                Bool: end_headers2 = (rf.flags & net.http2_frame.FLAG_END_HEADERS) == net.http2_frame.FLAG_END_HEADERS
                                match end_headers2
                                    true =>
                                        Array(Byte): this_block2 = resp_header_block
                                        resp_header_block = []
                                        match net.hpack.decode_header_block(this_block2, dyn)
                                            Err(e5: HpackError) => return Err(Http2TestError(e5.message))
                                            Ok(decoded2: Array(HttpHeader)) =>
                                                Int: di2 = 0
                                                loop
                                                    match di2 >= decoded2.len()
                                                        true => break
                                                        false => ()
                                                    HttpHeader: dh3 = decoded2.get(di2)
                                                    match dh3.name == ":status"
                                                        true =>
                                                            match dh3.value as Int
                                                                Ok(sv2: Int) =>
                                                                    resp_status = sv2
                                                                Err(_) => ()
                                                        false =>
                                                            resp_headers.append(dh3)
                                                    di2 = di2 + 1
                                    false => ()
                            0 =>
                                match net.http2_frame.parse_data_payload(rf.payload, rf.flags)
                                    Err(e6: Http2Error) => return Err(Http2TestError(e6.message))
                                    Ok(chunk: Array(Byte)) =>
                                        resp_body = resp_body.concat(chunk)
                                        Bool: end_stream2 = (rf.flags & net.http2_frame.FLAG_END_STREAM) == net.http2_frame.FLAG_END_STREAM
                                        match end_stream2
                                            true =>
                                                resp_done = true
                                            false => ()
                            _ =>
                                ()

            conn.close()
            return Ok(H2ClientResponse(resp_status, resp_headers, resp_body))

# ── Security-review probes: confirm the server actually rejects the two
# resource-exhaustion vectors found in the July 2026 review (docs/status.md)
# rather than just checking that the fix didn't break the happy path above.
# Both return `true` when the server correctly rejects the malicious input
# (observed as the connection closing — the next frame read fails).

# The server sends its own initial SETTINGS frame right after the preface,
# before it has even looked at anything the client sent afterward — so the
# very first frame a probe reads back is *always* that SETTINGS frame,
# rejection or not. Skips past any SETTINGS frame (the server's initial
# one, or an ACK of the one this probe itself sent) and only concludes
# "rejected" once a read genuinely fails (connection closed); concludes
# "not rejected" if any other, substantive frame type comes back instead.
# Bounded at 5 reads so a genuinely unexpected response can't hang the test.
fn expect_connection_closed(conn: TcpConnection) -> Bool
    Int: attempts = 0
    loop
        match attempts >= 5
            true => return false
            false => ()
        attempts = attempts + 1
        match read_frame_from_conn(conn)
            Err(_) => return true
            Ok(rf: TestReadFrame) =>
                match rf.frame_type == 4
                    true => ()
                    false => return false
    return false

# Sends a single DATA frame bigger than the server's own advertised
# SETTINGS_MAX_FRAME_SIZE (net.http2's DEFAULT_MAX_FRAME_SIZE, 16384) —
# before the fix, read_one_frame accepted anything up to the protocol's
# absolute 16MB ceiling regardless of what net.http2 itself advertised.
fn oversized_frame_probe(host: String, port: Int) -> Bool
    match net.tcp.connect(host, port)
        Err(_) => return false
        Ok(conn: TcpConnection) =>
            Array(Byte): preface = core.bytes.from_string("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
            conn.send_bytes(preface)
            Array(Byte): empty_settings = []
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, empty_settings))

            Array(HttpHeader): req_headers = [HttpHeader(":method", "POST"), HttpHeader(":scheme", "http"), HttpHeader(":authority", host + ":" + (port as String)), HttpHeader(":path", "/echo")]
            DynamicTable: req_enc_dyn2 = net.hpack.new_dynamic_table(4096)
            Array(Byte): header_block = net.hpack.encode_header_block(req_headers, req_enc_dyn2)
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, net.http2_frame.FLAG_END_HEADERS, 1, header_block))

            Int: oversized_len = net.http2_frame.DEFAULT_MAX_FRAME_SIZE
            oversized_len = oversized_len + 1000
            String: oversized_str = repeat_char("Z", oversized_len)
            Array(Byte): oversized_body = core.bytes.from_string(oversized_str)
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_DATA, net.http2_frame.FLAG_END_STREAM, 1, oversized_body))

            Bool: rejected = expect_connection_closed(conn)
            conn.close()
            return rejected

# Sends a HEADERS frame without END_HEADERS, then 101 CONTINUATION frames
# (net.http2's internal MAX_CONTINUATION_FRAMES cap is 100, not itself
# public — a black-box probe from outside the module, same as any real
# attacker, doesn't get to read it either) each still without END_HEADERS
# — before the fix this accumulated forever (the "HTTP/2 CONTINUATION
# Flood" DoS class, CVE-2024-27316 and siblings) since nothing ever
# stopped the peer from simply never setting END_HEADERS.
fn continuation_flood_probe(host: String, port: Int) -> Bool
    match net.tcp.connect(host, port)
        Err(_) => return false
        Ok(conn: TcpConnection) =>
            Array(Byte): preface = core.bytes.from_string("PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
            conn.send_bytes(preface)
            Array(Byte): empty_settings = []
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_SETTINGS, 0, 0, empty_settings))

            Array(Byte): first_fragment = core.bytes.from_string("XX")
            conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_HEADERS, 0, 1, first_fragment))

            Array(Byte): cont_chunk = core.bytes.from_string("YY")
            Int: i = 0
            loop
                match i >= 101
                    true => break
                    false => ()
                conn.send_bytes(net.http2_frame.pack_frame(net.http2_frame.FRAME_CONTINUATION, 0, 1, cont_chunk))
                i = i + 1

            Bool: rejected = expect_connection_closed(conn)
            conn.close()
            return rejected

# ── Test bodies (concurrent client+server, established idiom) ────────────

future fn fetch(method: String, path: String, body: Array(Byte)) -> Result(H2ClientResponse)
    return h2c_request("127.0.0.1", PORT, method, path, body)

future fn oversized_frame_check() -> Bool
    return oversized_frame_probe("127.0.0.1", PORT)

future fn continuation_flood_check() -> Bool
    return continuation_flood_probe("127.0.0.1", PORT)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen succeeds: " + e.message, false)
        Ok(listener: TcpListener) =>
            Promise(()): server = accept_loop(listener, 8)

            Array(Byte): no_body = []
            Promise(Result(H2ClientResponse)): p1 = fetch("GET", "/hello", no_body)
            Result(Result(H2ClientResponse)): outer1 = p1.await()
            match outer1
                Err(_) => t.assert_true("GET /hello await did not error", false)
                Ok(inner1: Result(H2ClientResponse)) =>
                    match inner1
                        Err(e2: Http2TestError) => t.assert_true("GET /hello: " + e2.message, false)
                        Ok(r1: H2ClientResponse) =>
                            t.assert_eq_int("GET /hello status", r1.status, 200)
                            t.assert_eq_string("GET /hello body", core.bytes.to_string(r1.body), "hello h2")
                            match find_header(r1.headers, "x-method")
                                Some(v: String) => t.assert_eq_string("GET /hello x-method header", v, "GET")
                                None => t.assert_true("GET /hello x-method header present", false)

            Promise(Result(H2ClientResponse)): p2 = fetch("GET", "/status/404", no_body)
            Result(Result(H2ClientResponse)): outer2 = p2.await()
            match outer2
                Err(_) => t.assert_true("GET /status/404 await did not error", false)
                Ok(inner2: Result(H2ClientResponse)) =>
                    match inner2
                        Err(e3: Http2TestError) => t.assert_true("GET /status/404: " + e3.message, false)
                        Ok(r2: H2ClientResponse) =>
                            t.assert_eq_int("GET /status/404 status", r2.status, 404)

            Array(Byte): echo_body = core.bytes.from_string("round trip me through HPACK and framing")
            Promise(Result(H2ClientResponse)): p3 = fetch("POST", "/echo", echo_body)
            Result(Result(H2ClientResponse)): outer3 = p3.await()
            match outer3
                Err(_) => t.assert_true("POST /echo await did not error", false)
                Ok(inner3: Result(H2ClientResponse)) =>
                    match inner3
                        Err(e4: Http2TestError) => t.assert_true("POST /echo: " + e4.message, false)
                        Ok(r3: H2ClientResponse) =>
                            t.assert_eq_int("POST /echo status", r3.status, 200)
                            t.assert_eq_string("POST /echo body round trip", core.bytes.to_string(r3.body), "round trip me through HPACK and framing")

            # A response body large enough to require CONTINUATION-free
            # but multi-DATA-frame delivery (bigger than the default
            # SETTINGS_MAX_FRAME_SIZE of 16384), still well under the
            # 65535-byte flow-control window this minimal test client
            # never replenishes.
            String: medium_str = repeat_char("Y", 30000)
            Array(Byte): medium_body = core.bytes.from_string(medium_str)
            Promise(Result(H2ClientResponse)): p4 = fetch("POST", "/echo", medium_body)
            Result(Result(H2ClientResponse)): outer4 = p4.await()
            match outer4
                Err(_) => t.assert_true("POST /echo (30000 bytes) await did not error", false)
                Ok(inner4: Result(H2ClientResponse)) =>
                    match inner4
                        Err(e5: Http2TestError) => t.assert_true("POST /echo (30000 bytes): " + e5.message, false)
                        Ok(r4: H2ClientResponse) =>
                            t.assert_eq_int("POST /echo (30000 bytes) status", r4.status, 200)
                            t.assert_eq_int("POST /echo (30000 bytes) body length round trip", r4.body.len(), 30000)
                            t.assert_eq_bool("POST /echo (30000 bytes) body content round trip", core.bytes.to_string(r4.body) == medium_str, true)

            Promise(Result(H2ClientResponse)): p_tr1 = fetch("GET", "/trailers", no_body)
            Result(Result(H2ClientResponse)): outer_tr1 = p_tr1.await()
            match outer_tr1
                Err(_) => t.assert_true("GET /trailers await did not error", false)
                Ok(inner_tr1: Result(H2ClientResponse)) =>
                    match inner_tr1
                        Err(e_tr1: Http2TestError) => t.assert_true("GET /trailers: " + e_tr1.message, false)
                        Ok(r_tr1: H2ClientResponse) =>
                            t.assert_eq_int("GET /trailers status", r_tr1.status, 200)
                            t.assert_eq_string("GET /trailers body", core.bytes.to_string(r_tr1.body), "trailed body")
                            match find_header(r_tr1.headers, "grpc-status")
                                Some(v_tr1: String) => t.assert_eq_string("GET /trailers grpc-status trailer", v_tr1, "0")
                                None => t.assert_true("GET /trailers grpc-status trailer present", false)
                            match find_header(r_tr1.headers, "grpc-message")
                                Some(v_tr2: String) => t.assert_eq_string("GET /trailers grpc-message trailer", v_tr2, "OK")
                                None => t.assert_true("GET /trailers grpc-message trailer present", false)

            Promise(Result(H2ClientResponse)): p_tr2 = fetch("GET", "/trailers-empty-body", no_body)
            Result(Result(H2ClientResponse)): outer_tr2 = p_tr2.await()
            match outer_tr2
                Err(_) => t.assert_true("GET /trailers-empty-body await did not error", false)
                Ok(inner_tr2: Result(H2ClientResponse)) =>
                    match inner_tr2
                        Err(e_tr2: Http2TestError) => t.assert_true("GET /trailers-empty-body: " + e_tr2.message, false)
                        Ok(r_tr2: H2ClientResponse) =>
                            t.assert_eq_int("GET /trailers-empty-body status", r_tr2.status, 200)
                            t.assert_eq_int("GET /trailers-empty-body body length", r_tr2.body.len(), 0)
                            match find_header(r_tr2.headers, "grpc-status")
                                Some(v_tr3: String) => t.assert_eq_string("GET /trailers-empty-body grpc-status trailer", v_tr3, "0")
                                None => t.assert_true("GET /trailers-empty-body grpc-status trailer present", false)

            Promise(Bool): p5 = oversized_frame_check()
            Result(Bool): outer5 = p5.await()
            match outer5
                Err(_) => t.assert_true("oversized-frame probe await did not error", false)
                Ok(rejected5: Bool) => t.assert_true("server rejects a DATA frame larger than its advertised max frame size", rejected5)

            Promise(Bool): p6 = continuation_flood_check()
            Result(Bool): outer6 = p6.await()
            match outer6
                Err(_) => t.assert_true("CONTINUATION-flood probe await did not error", false)
                Ok(rejected6: Bool) => t.assert_true("server rejects a CONTINUATION-frame flood past MAX_CONTINUATION_FRAMES", rejected6)

    t.print_summary("net.http2 (RFC 9113 connection state machine + flow control)")
    return t.failed

fn find_header(headers: Array(HttpHeader), name: String) -> Option(String)
    Int: i = 0
    loop
        match i >= headers.len()
            true => return None
            false => ()
        HttpHeader: h = headers.get(i)
        match h.name == name
            true => return Some(h.value)
            false => ()
        i = i + 1

fn repeat_char(c: String, n: Int) -> String
    Array(Byte): cb = core.bytes.from_string(c)
    Byte: b = cb.get(0)
    Array(Byte): out = Array.with_capacity(n)
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        out.append(b)
        i = i + 1
    return core.bytes.to_string(out)
