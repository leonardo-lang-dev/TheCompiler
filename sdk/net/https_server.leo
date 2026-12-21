# net.https_server — net.http_server's own protocol logic, run over
# TlsConnection instead of TcpConnection.
#
# Structural interface conformance (docs/leonardo-spec.md's "Structural
# conformance", net.connection.Sendable) means net.http_server's
# `write_response`/`write_response_keep_alive` already accept a
# TlsConnection directly — no `_tls`-suffixed twin needed for those, and
# none exists here anymore. `TcpConnection`/`TlsConnection` themselves
# still stay two nominally distinct interfaces (their non-shared methods —
# `with`'s differing closure-parameter type, `TlsConnection`'s
# `peer_subject`/`alpn_protocol`, `TcpConnection`'s `as_stream` — mean
# they were never candidates to fully merge), but the SHARED
# `send_bytes`/`recv_bytes`/`close` surface `Sendable` covers is exactly
# what let those two duplicate write-path functions disappear. The
# request-READ side (`recv_exact`/`read_chunked_body`/`read_request`)
# still gets its own `TlsConnection`-typed twin here — this pass is
# scoped to the write path only (the concrete duplication this feature
# was motivated by); unifying the read path onto `Sendable` too is
# future work, not a technical blocker. Everything genuinely
# transport-agnostic is reused — never re-derived — from net.http
# (`find_crlf`/`parse_header_line`/`decode_chunked`/`is_chunked_response`/
# `find_header_end`/`parse_hex`) and net.http_server
# (`parse_request_line`/`content_length_of`/`chunked_body_complete`/
# `parse_query`/`reason_phrase`/response builders — all promoted to
# `public` there specifically for this reuse).
#
# Same accept-loop-is-the-caller's-job shape as net.http_server (see that
# module's own header comment for why `future fn` rules that out as a
# library-provided `serve()`): stand this up with `net.tls.listen(...)` +
# a `future fn` accept loop calling `TlsListener.accept()` — no new
# TlsListener method needed, `accept()` already exists and already supports
# exactly this pattern (tests/sdk_http_server_test.leo's TCP version is the
# reference; tests/sdk_https_server_test.leo is this module's own).
module net.https_server

import net.tls
import net.http
import net.http_server
import core.bytes
import core.strings

# Bound on how much a chunked request body can grow while we're still
# accumulating it — same value and same rationale as net.http_server's own
# MAX_CHUNKED_BODY_BYTES (a malformed/hostile peer that never sends a
# terminating zero-size chunk would otherwise grow this without limit).
# Kept as a small, independent duplicate rather than exported from
# net.http_server — a single Int constant isn't worth widening that
# module's public surface over.
const Int: MAX_CHUNKED_BODY_BYTES = 16777216

# Each recv_bytes() request is capped at 65536 bytes rather than the
# full remaining `n - result.len()` — an O(n²) allocation-volume cliff
# for large `n` otherwise; see docs/status.md's write-up on
# cluster.rpc.recv_exact, the sibling copy of this exact loop.
sync fn recv_exact_tls(conn: TlsConnection, n: Int) -> Array(Byte)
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
    return result

sync fn read_chunked_body_tls(conn: TlsConnection, initial: Array(Byte)) -> Array(Byte)
    Array(Byte): buf = initial
    loop
        match net.http_server.chunked_body_complete(buf)
            true => break
            false => ()
        match buf.len() > MAX_CHUNKED_BODY_BYTES
            true => break
            false => ()
        Array(Byte): chunk = conn.recv_bytes(65536)
        match chunk.len() == 0
            true => break
            false =>
                buf = buf.concat(chunk)
    return net.http.decode_chunked(buf)

# Identical shape/behavior to net.http_server.read_request — see that
# function's own comment for why the header block is read incrementally.
# Only the connection type differs.
public sync fn read_request_tls(conn: TlsConnection) -> Result(HttpRequest)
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
        true =>
            return Err(HttpServerError("connection closed before request headers were complete"))
        false =>
            Array(Byte): head_bytes = buf.copy(0, sep)
            Array(Byte): leftover = buf.copy(sep + 4, buf.len())
            Array(String): lines = core.strings.split(core.bytes.to_string(head_bytes), "\r\n")
            match lines.len() == 0
                true =>
                    return Err(HttpServerError("empty request"))
                false =>
                    match net.http_server.parse_request_line(lines.get(0))
                        None =>
                            return Err(HttpServerError("malformed request line: '" + lines.get(0) + "'"))
                        Some(rl: RequestLine) =>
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
                            Bool: is_chunked = net.http_server.transfer_encoding_is_chunked(headers) bail
                            match is_chunked
                                true =>
                                    # See net.http_server.read_request's own
                                    # comment: RFC 9112 §6.3 -- reject a request
                                    # declaring both Transfer-Encoding: chunked
                                    # and Content-Length rather than silently
                                    # preferring one.
                                    match net.http_server.find_header(headers, "Content-Length")
                                        Some(_) => return Err(HttpServerError("request has both Content-Length and Transfer-Encoding: chunked"))
                                        None => ()
                                    Array(Byte): body = read_chunked_body_tls(conn, leftover)
                                    return Ok(HttpRequest(rl.method, rl.path, rl.query, rl.version, headers, body))
                                false =>
                                    Int: clen = net.http_server.validated_content_length(headers) bail
                                    Array(Byte): body = leftover
                                    match body.len() < clen
                                        true  =>
                                            body = body.concat(recv_exact_tls(conn, clen - body.len()))
                                        false =>
                                            body = body.copy(0, clen)
                                    return Ok(HttpRequest(rl.method, rl.path, rl.query, rl.version, headers, body))

# write_response_tls/write_response_keep_alive_tls used to live here as
# byte-for-byte duplicates of net.http_server.write_response/
# write_response_keep_alive, differing only in the connection parameter's
# type (TlsConnection vs TcpConnection) — the exact limitation this
# module's own header comment used to describe as a fundamental language
# gap ("Leonardo has no structural/duck-typed interface conformance
# today"). That gap is closed (docs/leonardo-spec.md's "Structural
# conformance", net.connection.Sendable): net.http_server.write_response/
# write_response_keep_alive now take `conn: Sendable` and accept a
# TlsConnection directly — callers here use those two functions instead.
