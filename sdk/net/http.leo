# net.http — HTTP/1.1 client, written in Leonardo on top of net.tcp/net.tls.
#
# net.tcp/net.tls already wrap the one thing Leonardo genuinely cannot do
# on its own — raw socket/TLS syscalls (connect/send/recv/handshake).
# Everything past that boundary — building a request line, reading the
# response, splitting status line / headers / body — is plain string and
# byte-array manipulation, so it belongs in Leonardo, not in a second C
# module duplicating what net.tcp/net.tls already provide.
#
# This client always sends an unconditional `Connection: close`, but a
# real server is not obligated to close its end promptly just because the
# client asked to — recv-until-EOF alone hung forever against the Google
# Cloud Firestore emulator's Netty-based HTTP/1.1 server, which answers
# fully (status line, headers including `Content-Length`, complete body)
# and then simply leaves the socket open. `recv_all_tcp`/`recv_all_tls`
# read incrementally and stop as soon as `is_response_complete` can prove
# the framing declared by the response itself (`Content-Length`, or
# `Transfer-Encoding: chunked` terminated by its own zero-size chunk) is
# fully buffered — never waiting on a second read the peer may never
# answer. Only a response with NEITHER header (a legitimate close-
# delimited HTTP/1.0-style body) still falls back to reading until the
# peer actually closes, which is the one case where that's the correct
# strategy rather than an accident of most servers closing promptly.
# `parse_response_bytes` still DOES decode `Transfer-Encoding: chunked`
# response bodies after the fact (needed for real-world servers that
# chunk regardless of what `Connection` header the client sent — see
# decode_chunked's own comment).
#
# A handful of the wire-level primitives below (`find_byte`, `find_crlf`,
# `parse_header_line`, `find_header_end`, `decode_chunked`,
# `is_chunked_response`, `hex_digit_value`/`parse_hex`) are `public`
# specifically so `net.http_server` (the server side of the same
# protocol) can reuse them instead of duplicating byte-level parsing
# logic — CRLF scanning and chunk decoding don't care whether the bytes
# came from a request or a response. `build_request_bytes`/
# `parse_response_bytes` are also `public`, for the same reuse reason, one
# level up: a test or tool that needs a raw mTLS client (this client's own
# `request()` only ever does `net.tls.connect_client`'s system-trust-store
# HTTPS, never `net.tls.connect`'s CA-pinned mTLS — see
# tests/sdk_https_server_test.leo, which needs exactly that to talk to a
# self-signed test cert) can build/parse real HTTP/1.1 bytes without
# hand-rolling request/response framing again. Everything else here stays
# client-specific (`request`/`get`/`post`, `HttpResponse`, URL parsing).
module net.http

import net.tcp
import net.tls
import core.bytes
import core.strings
import core.math
import os.time

public type HttpHeader(name: String, value: String)
public type HttpResponse(status: Int, headers: Array(HttpHeader), body: Array(Byte))
public type HttpError(message: String)
public type UrlParts(scheme: String, host: String, port: Int, path: String)

# Returns Option(Int) rather than a bespoke "found" carrier — `pos` is
# only ever read when the search succeeds, so a hand-rolled struct
# doesn't earn its keep over the builtin the rest of this file already
# uses (net.tcp.connect's Result, parse_status/parse_url below).
public fn find_byte(s: String, target: Int, from: Int) -> Option(Int)
    Int: n = s.len()
    Int: i = from
    loop
        match i >= n
            true => return None
            false => ()
        match s.byte_at(i) == target
            true  => return Some(i)
            false => ()
        i = i + 1

# Splits "http://host[:port][/path]" or "https://host[:port][/path]" into
# its pieces. Defaults: port 80 (http) / 443 (https), path "/". None for
# anything not starting with one of those two literal schemes.
public fn parse_url(url: String) -> Option(UrlParts)
    Int: n = url.len()
    return when
        n >= 7 and url.substring(0, 7) == "http://" => parse_url_rest(url, 7, "http", 80)
        n >= 8 and url.substring(0, 8) == "https://" => parse_url_rest(url, 8, "https", 443)
        _ => None

fn parse_url_rest(url: String, scheme_start: Int, scheme: String, default_port: Int) -> Option(UrlParts)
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
            # String → Int is a fallible cast returning Result(Int) (docs/
            # cast-table.md). The digit loop above guarantees the slice is
            # all digits, so Err here means an EMPTY port ("host:", ":"
            # followed by a non-digit) — keep the default port for that,
            # matching how the rest of parse_url treats missing pieces.
            port = (url.substring(port_start, i) as Int) otherwise default_port
        false => ()
    String: path = "/"
    match i < n and url.byte_at(i) == 47
        true  =>
            path = url.substring(i, n)
        false => ()
    return Some(UrlParts(scheme, host, port, path))

# Builds a complete request as raw bytes — the header block is always
# plain ASCII text (safe to build as a String), but `body` may be
# arbitrary binary data, so the two are only ever combined at the byte
# level, never by concatenating binary bytes into a String.
public fn build_request_bytes(method: String, path: String, host: String, headers: String, body: Array(Byte)) -> Array(Byte)
    String: head = method + " " + path + " HTTP/1.1\r\n"
    head = head + "Host: " + host + "\r\n"
    head = head + "Connection: close\r\n"
    match body.len() > 0
        true  =>
            head = head + "Content-Length: " + (body.len() as String) + "\r\n"
        false => ()
    head = head + headers
    head = head + "\r\n"
    Array(Byte): head_bytes = core.bytes.from_string(head)
    return head_bytes.concat(body)

# `deadline` is an os.time.monotonic_millis() instant, or 0 for none
# (`request_with_timeout`). Each read waits at most until the deadline,
# not a fresh timeout per read, so a peer trickling bytes can't keep it
# going. A read that comes back empty once the deadline has passed is the
# timeout; one that comes back empty before it is the peer closing.
fn recv_all_tcp(conn: TcpConnection, deadline: Int, timeout_ms: Int) -> Result(Array(Byte))
    Array(Byte): result = []
    loop
        match deadline > 0
            true =>
                Int: left = deadline - os.time.monotonic_millis()
                match left <= 0
                    true => return Err(timed_out(timeout_ms))
                    false => conn.set_recv_timeout(left)
            false => ()
        Array(Byte): chunk = conn.recv_bytes(65536)
        match chunk.len() == 0
            true  =>
                match deadline > 0 and os.time.monotonic_millis() >= deadline
                    true => return Err(timed_out(timeout_ms))
                    false => break
            false =>
                result = result.concat(chunk)
                match is_response_complete(result)
                    true  => break
                    false => ()
    return Ok(result)

fn recv_all_tls(conn: TlsConnection, deadline: Int, timeout_ms: Int) -> Result(Array(Byte))
    Array(Byte): result = []
    loop
        match deadline > 0
            true =>
                Int: left = deadline - os.time.monotonic_millis()
                match left <= 0
                    true => return Err(timed_out(timeout_ms))
                    false => conn.set_recv_timeout(left)
            false => ()
        Array(Byte): chunk = conn.recv_bytes(65536)
        match chunk.len() == 0
            true  =>
                match deadline > 0 and os.time.monotonic_millis() >= deadline
                    true => return Err(timed_out(timeout_ms))
                    false => break
            false =>
                result = result.concat(chunk)
                match is_response_complete(result)
                    true  => break
                    false => ()
    return Ok(result)

fn timed_out(timeout_ms: Int) -> HttpError
    return HttpError("timed out: no complete response within " + (timeout_ms as String) + " ms")

# True once `raw` (a possibly-partial response read so far) contains a
# complete HTTP/1.1 response per its OWN declared framing — used by
# recv_all_tcp/recv_all_tls to stop reading without waiting for the peer
# to close the connection (see this module's own header comment for why
# that can never be assumed). Returns false — "keep reading" — whenever
# the framing itself isn't fully known yet (headers not yet complete) or
# when the response declares neither `Content-Length` nor `Transfer-
# Encoding: chunked`, in which case read-until-close really is the only
# correct strategy and the caller's existing EOF-based loop exit still
# applies unchanged.
public fn is_response_complete(raw: Array(Byte)) -> Bool
    match find_header_end(raw)
        None => return false
        Some(sep: Int) =>
            Array(Byte): head_bytes = raw.copy(0, sep)
            Array(Byte): body = raw.copy(sep + 4, raw.len())
            Array(String): lines = core.strings.split(core.bytes.to_string(head_bytes), "\r\n")
            Option(Int): content_length = None
            Bool: chunked = false
            Int: i = 1
            loop
                match i >= lines.len()
                    true => break
                    false => ()
                match parse_header_line(lines.get(i))
                    Some(h: HttpHeader) =>
                        match core.strings.equals_ignore_case(h.name, "Content-Length")
                            true =>
                                match h.value as Int
                                    Ok(n: Int) =>
                                        content_length = Some(n)
                                    Err(bad: String) => ()
                            false => ()
                        match core.strings.equals_ignore_case(h.name, "Transfer-Encoding") and core.strings.contains(h.value, "chunked")
                            true  =>
                                chunked = true
                            false => ()
                    None => ()
                i = i + 1
            match chunked
                true  => return chunked_body_complete(body)
                false =>
                    match content_length
                        Some(n: Int) => return body.len() >= n
                        None => return false

# True once `body` (bytes received so far, past the header terminator)
# contains a complete `Transfer-Encoding: chunked` stream — walks the same
# chunk framing `decode_chunked` decodes, but tolerates a stream that ends
# mid-chunk (not enough data read yet) by returning false instead of
# treating it as malformed; only the terminal zero-size chunk, followed by
# its own trailing CRLF (the empty trailer section), counts as complete.
fn chunked_body_complete(body: Array(Byte)) -> Bool
    Int: pos = 0
    Int: n = body.len()
    loop
        match find_crlf(body, pos)
            None => return false
            Some(line_end: Int) =>
                String: size_line = core.bytes.to_string(body.copy(pos, line_end))
                String: size_str = size_line
                match core.strings.index_of(size_line, ";")
                    Some(sp: Int) =>
                        size_str = size_line.substring(0, sp)
                    None => ()
                Int: chunk_size = parse_hex(size_str)
                match chunk_size == 0
                    true =>
                        Int: term = line_end + 2
                        return term + 1 < n and (body.get(term) as Int) == 13 and (body.get(term + 1) as Int) == 10
                    false =>
                        Int: data_start = line_end + 2
                        Int: data_end = data_start + chunk_size
                        match data_end + 1 < n
                            true  =>
                                pos = data_end + 2
                            false => return false
    return false

public fn parse_status(status_line: String) -> Option(Int)
    # The code sits between the first and second space ("HTTP/1.1 200 OK")
    # — the reason phrase after it means reading to the end of the line is
    # wrong whenever a reason phrase is present (every real server sends
    # one).
    Int: sp = find_byte(status_line, 32, 0) bail
    Int: code_end = status_line.len()
    match find_byte(status_line, 32, sp + 1)
        Some(sp2: Int) =>
            code_end = sp2
        None => ()
    match status_line.substring(sp + 1, code_end) as Int
        Ok(code: Int) => return Some(code)
        Err(bad: String) => return None

# Locates the byte offset of the CRLFCRLF header/body separator in a raw
# response, searched at the byte level (not after converting the whole
# response to a String) so a binary body can never corrupt the search.
public fn find_header_end(raw: Array(Byte)) -> Option(Int)
    Int: n = raw.len()
    Int: i = 0
    loop
        match i + 3 >= n
            true => break
            false => ()
        match (raw.get(i) as Int) == 13 and (raw.get(i + 1) as Int) == 10 and (raw.get(i + 2) as Int) == 13 and (raw.get(i + 3) as Int) == 10
            true  => return Some(i)
            false => ()
        i = i + 1
    return None

public fn parse_header_line(line: String) -> Option(HttpHeader)
    match core.strings.index_of(line, ": ")
        None => return None
        Some(p: Int) => return Some(HttpHeader(line.substring(0, p), line.substring(p + 2, line.len())))

# Byte-level CRLF search, starting at `from` — used by the chunked-body
# decoder below, where the chunk-size line is ASCII text but the chunk
# *data* right after it is arbitrary binary, so this can't go through
# String conversion the way header-line splitting does.
public fn find_crlf(data: Array(Byte), from: Int) -> Option(Int)
    Int: n = data.len()
    Int: i = from
    loop
        match i + 1 >= n
            true => break
            false => ()
        match (data.get(i) as Int) == 13 and (data.get(i + 1) as Int) == 10
            true  => return Some(i)
            false => ()
        i = i + 1
    return None

public sync fn hex_digit_value(c: Int) -> Int
    return when
        c >= 48 and c <= 57 => c - 48
        c >= 97 and c <= 102 => c - 87
        c >= 65 and c <= 70 => c - 55
        _ => 0

public sync fn parse_hex(s: String) -> Int
    Int: v = 0
    Int: i = 0
    loop
        match i >= s.len()
            true => break
            false =>
                v = (v * 16) + hex_digit_value(s.byte_at(i))
                i = i + 1
    return v

# Decodes an HTTP/1.1 `Transfer-Encoding: chunked` body: each chunk is a
# hex size line (an optional `;extension` after the size is discarded, no
# real server this pipeline talks to sends one, but ignoring it rather
# than choking on it costs nothing), CRLF, that many data bytes, CRLF,
# repeated until a zero-size chunk marks the end. Needed for real-world
# registries — e.g. Docker Hub's Cloudflare-fronted `auth.docker.io`
# ignores this client's `Connection: close` and always chunks its
# response bodies regardless of HTTP version, so recv-until-EOF alone
# returns chunk-framing bytes, not the payload.
public fn decode_chunked(body: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Int: pos = 0
    Int: n = body.len()
    loop
        match pos >= n
            true => break
            false => ()
        match find_crlf(body, pos)
            None => break
            Some(line_end: Int) =>
                String: size_line = core.bytes.to_string(body.copy(pos, line_end))
                String: size_str = size_line
                match core.strings.index_of(size_line, ";")
                    Some(sp: Int) =>
                        size_str = size_line.substring(0, sp)
                    None => ()
                Int: chunk_size = parse_hex(size_str)
                match chunk_size == 0
                    true => break
                    false =>
                        Int: data_start = line_end + 2
                        out = out.concat(body.copy(data_start, data_start + chunk_size))
                        pos = data_start + chunk_size + 2
    return out

public fn is_chunked_response(headers: Array(HttpHeader)) -> Bool
    Int: i = 0
    loop
        match i >= headers.len()
            true => break
            false => ()
        HttpHeader: h = headers.get(i)
        match core.strings.equals_ignore_case(h.name, "Transfer-Encoding") and core.strings.contains(h.value, "chunked")
            true => return true
            false => ()
        i = i + 1
    return false

public fn parse_response_bytes(raw: Array(Byte)) -> Result(HttpResponse)
    Int: sep = find_header_end(raw) bail fn() => HttpError("malformed HTTP response (no header terminator)")
    Array(Byte): head_bytes = raw.copy(0, sep)
    Array(Byte): body = raw.copy(sep + 4, raw.len())
    Array(String): lines = core.strings.split(core.bytes.to_string(head_bytes), "\r\n")
    match lines.len() == 0
        true =>
            return Err(HttpError("malformed HTTP response (empty header block)"))
        false => ()
    Int: status = parse_status(lines.get(0)) bail fn() => HttpError("malformed HTTP status line")
    Array(HttpHeader): headers = []
    Int: i = 1
    loop
        match i >= lines.len()
            true => break
            false => ()
        match parse_header_line(lines.get(i))
            Some(h: HttpHeader) =>
                headers.append(h)
            None => ()
        i = i + 1
    Array(Byte): final_body = body
    match is_chunked_response(headers)
        true =>
            final_body = decode_chunked(body)
        false => ()
    return Ok(HttpResponse(status, headers, final_body))

# Case-insensitive header lookup — HTTP header names are case-insensitive
# by spec (RFC 7230 §3.2), and this pipeline needs to read registry
# response headers like `Www-Authenticate`/`Location`/`Docker-Content-
# Digest` regardless of the exact casing a given server sends.
public fn find_header(resp: HttpResponse, name: String) -> Option(String)
    Int: i = 0
    loop
        match i >= resp.headers.len()
            true => break
            false => ()
        HttpHeader: h = resp.headers.get(i)
        match core.strings.equals_ignore_case(h.name, name)
            true  => return Some(h.value)
            false => ()
        i = i + 1
    return None

# headers: extra header lines, each already formatted "Key: Value\r\n"
# (pass "" for none). body: raw request body bytes (pass [] for none) —
# binary-safe, unlike a String parameter, which is what a registry blob
# PUT needs.
public fn request(method: String, url: String, headers: String, body: Array(Byte)) -> Result(HttpResponse)
    return request_with_timeout(method, url, headers, body, 0)

# `request`, bounded: Err(HttpError("timed out: ...")) when the complete
# response hasn't arrived `timeout_ms` after the call. One deadline covers
# everything: connecting (an unreachable host, a server that never accepts
# or never answers the TLS handshake) and the whole response, however it
# arrives — not each read. `timeout_ms` <= 0 waits as long as it takes
# (`request`). Resolving the name counts against it too.
public fn request_with_timeout(method: String, url: String, headers: String, body: Array(Byte), timeout_ms: Int) -> Result(HttpResponse)
    return request_with(method, url, headers, body, HttpOptions(0, timeout_ms, ""))

# How a request connects and how long it may take. `timeout_ms` bounds the
# whole request, as `request_with_timeout`'s, and `connect_ms` connecting
# alone (the name's lookup and the TLS handshake included): a server that
# works for minutes before it answers needs a long `timeout_ms`, and one
# whose machine is gone should be found out in seconds. When `connect_ms`
# passes without a connection the error is "cannot connect: ..."; "timed
# out: ..." stays `timeout_ms`'s, which wins when it would pass first. <= 0
# is no bound, for either. `ca`: the file (PEM) of the only CA to trust for
# https://, "" for the system's trust store.
public type HttpOptions(connect_ms: Int, timeout_ms: Int, ca: String)

# `request` with options.
public fn request_with(method: String, url: String, headers: String, body: Array(Byte), options: HttpOptions) -> Result(HttpResponse)
    UrlParts: parts = parse_url(url) bail fn() => HttpError("unsupported or missing scheme (expected http:// or https://): " + url)
    check_ca(parts, options) bail
    Int: timeout_ms = options.timeout_ms
    Int: deadline = deadline_after(timeout_ms)
    match parts.scheme == "https"
        true =>
            TlsConnection: conn = open_tls(parts, options, deadline) bail
            Array(Byte): req = build_request_bytes(method, parts.path, parts.host, headers, body)
            conn.send_bytes(req)
            Result(Array(Byte)): got = recv_all_tls(conn, deadline, timeout_ms)
            conn.close()
            match got
                Ok(raw: Array(Byte)) => return parse_response_bytes(raw)
                Err(e: HttpError) => return Err(e)
        false =>
            TcpConnection: conn = open_tcp(parts, options.connect_ms, deadline) bail
            Array(Byte): req = build_request_bytes(method, parts.path, parts.host, headers, body)
            conn.send_bytes(req)
            Result(Array(Byte)): got = recv_all_tcp(conn, deadline, timeout_ms)
            conn.close()
            match got
                Ok(raw: Array(Byte)) => return parse_response_bytes(raw)
                Err(e: HttpError) => return Err(e)

# A CA asked for on a connection that has no TLS is a mistake to report,
# not to ignore.
fn check_ca(parts: UrlParts, options: HttpOptions) -> Result(())
    match options.ca == "" or parts.scheme == "https"
        true => return Ok(())
        false => return Err(HttpError("a CA file is given for an http:// URL: " + parts.host))

# Connects within `connect_ms` and what's left of `deadline`, whichever is
# shorter (0 = none; neither: a plain connect). Running out of the deadline
# is the request's timeout ("timed out: ..."); running out of `connect_ms`,
# or any other failure, is "cannot connect: ...".
fn open_tcp(parts: UrlParts, connect_ms: Int, deadline: Int) -> Result(TcpConnection)
    ConnectBound: b = connect_bound(connect_ms, deadline)
    match b.ms > 0
        true =>
            match net.tcp.connect_timeout(parts.host, parts.port, b.ms)
                Ok(c: TcpConnection) => return Ok(c)
                Err(e: NetError) => return Err(connect_error(e, b.own))
        false =>
            match net.tcp.connect(parts.host, parts.port)
                Ok(c: TcpConnection) => return Ok(c)
                Err(e: NetError) => return Err(connect_error(e, false))

fn open_tls(parts: UrlParts, options: HttpOptions, deadline: Int) -> Result(TlsConnection)
    ConnectBound: b = connect_bound(options.connect_ms, deadline)
    match net.tls.connect_client_ca(parts.host, parts.port, options.ca, b.ms)
        Ok(c: TlsConnection) => return Ok(c)
        Err(e: NetError) => return Err(connect_error(e, b.own))

# How long connecting may take (0: as long as it takes); `own` when that is
# the connect's own bound, not what is left of the request's deadline.
type ConnectBound(ms: Int, own: Bool)

sync fn connect_bound(connect_ms: Int, deadline: Int) -> ConnectBound
    match deadline > 0
        true =>
            Int: left = time_left(deadline)
            match connect_ms > 0 and connect_ms < left
                true => return ConnectBound(connect_ms, true)
                false => return ConnectBound(left, false)
        false =>
            match connect_ms > 0
                true => return ConnectBound(connect_ms, true)
                false => return ConnectBound(0, false)

fn connect_error(e: NetError, own: Bool) -> HttpError
    match core.strings.starts_with(e.message, "timed out: ")
        true =>
            match own
                true => return HttpError("cannot connect: " + e.message.substring(11, e.message.len()))
                false => return HttpError(e.message)
        false => return HttpError("cannot connect: " + e.message)

# At least 1 ms: a deadline already passed still makes one bounded attempt.
fn time_left(deadline: Int) -> Int
    Int: left = deadline - os.time.monotonic_millis()
    match left > 0
        true => return left
        false => return 1

fn deadline_after(timeout_ms: Int) -> Int
    match timeout_ms > 0
        true => return os.time.monotonic_millis() + timeout_ms
        false => return 0

public fn get(url: String) -> Result(HttpResponse)
    Array(Byte): empty = []
    return request("GET", url, "", empty)

public fn post(url: String, body: String) -> Result(HttpResponse)
    return request("POST", url, "", core.bytes.from_string(body))

# ── Streaming responses ─────────────────────────────────────────────────
#
# `request` returns once the whole response is in. A response that is
# produced as it's sent — a language model's tokens, server-sent events —
# is read with `open_stream` instead: it returns once the status line and
# headers are in, and the body is then read a piece at a time, a line or
# an event as it arrives, with `Transfer-Encoding: chunked` decoded on the
# fly. `close()` before the end drops the connection, which is how a
# client tells a server like llama-server to stop generating.
#
#   HttpStream: s = net.http.open_stream("POST", url, headers, body, 10000) bail
#   loop
#       match s.read_event(60000) bail
#           Some(ev: SseEvent) => handle(ev.data)
#           None => break
#   s.close()
#
# Each read takes its own timeout (<= 0: wait as long as it takes): a
# stream may be quiet for a long time between two pieces, and is never
# bounded as a whole. A read that times out returns Err("timed out: ...")
# and leaves the stream as it was; the caller may read again or close it.

# A server-sent event (the `text/event-stream` format, HTML Living
# Standard §9.2): `data` is its `data:` lines joined with "\n"; `event`
# is "" when the event has no `event:` line ("message" by the standard's
# default); `id` is its `id:` line, "" when none.
public type SseEvent(event: String, data: String, id: String)

const Int: FRAMING_NONE = 0
const Int: FRAMING_LENGTH = 1
const Int: FRAMING_CHUNKED = 2
const Int: FRAMING_CLOSE = 3

const Int: CHUNK_SIZE = 0
const Int: CHUNK_DATA = 1
const Int: CHUNK_CRLF = 2
const Int: CHUNK_TRAILER = 3

# A chunk-size line or a trailer line longer than this is not HTTP.
const Int: MAX_FRAMING_LINE = 4096
const Int: MAX_HEAD_BYTES = 65536

public interface HttpStream
    private construct
    Int: code
    Array(HttpHeader): hdrs
    # One of the two, the other None: the scheme decides.
    Option(TcpConnection): tcp
    Option(TlsConnection): tls
    # Received, not yet through the body framing.
    Array(Byte): raw
    # Body bytes decoded, not yet returned by a read.
    Array(Byte): body
    Int: framing
    Int: content_left
    Int: chunk_state
    Int: chunk_left
    # The body's end is in `body` (its framing ended, or the peer closed
    # a close-delimited body): reads drain `body`, then return None.
    Bool: ended
    Bool: closed
    # `raw` holds bytes that came with the headers, not yet decoded: the
    # first read decodes them, so a malformed body is that read's error,
    # not open_stream's.
    Bool: pending

    public sync fn status() -> Int
        return code

    public sync fn headers() -> Array(HttpHeader)
        return hdrs

    # Case-insensitive, like find_header.
    public sync fn header(name: String) -> Option(String)
        Int: i = 0
        loop
            match i >= hdrs.len()
                true => break
                false => ()
            HttpHeader: h = hdrs.get(i)
            match core.strings.equals_ignore_case(h.name, name)
                true => return Some(h.value)
                false => ()
            i = i + 1
        return None

    # The next line of the body, without its "\n" or "\r\n"; the last
    # line may have neither. None at the end of the body.
    public sync fn read_line(timeout_ms: Int) -> Result(Option(String))
        Int: deadline = deadline_after(timeout_ms)
        loop
            match find_newline(body)
                Some(nl: Int) =>
                    Int: line_end = nl
                    match nl > 0 and (body.get(nl - 1) as Int) == 13
                        true =>
                            line_end = nl - 1
                        false => ()
                    String: line = core.bytes.to_string(body.copy(0, line_end))
                    body = body.copy(nl + 1, body.len())
                    return Ok(Some(line))
                None => ()
            match ended
                true =>
                    match body.len() > 0
                        true =>
                            String: last = core.bytes.to_string(body)
                            body = []
                            return Ok(Some(last))
                        false => return Ok(None)
                false => ()
            fill(deadline, timeout_ms) bail

    # The next server-sent event. Lines starting with ":" are comments,
    # fields other than data/event/id are ignored, and an event the body
    # ends in the middle of is dropped, as the standard says. An event
    # with no data line is not dispatched. None at the end of the body.
    public sync fn read_event(timeout_ms: Int) -> Result(Option(SseEvent))
        Int: deadline = deadline_after(timeout_ms)
        String: event = ""
        String: data = ""
        String: id = ""
        Bool: has_data = false
        loop
            Option(String): next = read_line(time_left_or_none(deadline)) bail
            match next
                None => return Ok(None)
                Some(line: String) =>
                    match line.len() == 0
                        true =>
                            match has_data
                                true => return Ok(Some(SseEvent(event, data, id)))
                                false =>
                                    event = ""
                                    id = ""
                        false =>
                            match line.byte_at(0) == 58
                                true => ()
                                false =>
                                    String: field = line
                                    String: value = ""
                                    match core.strings.index_of(line, ":")
                                        Some(c: Int) =>
                                            field = line.substring(0, c)
                                            Int: vstart = c + 1
                                            match vstart < line.len() and line.byte_at(vstart) == 32
                                                true =>
                                                    vstart = vstart + 1
                                                false => ()
                                            value = line.substring(vstart, line.len())
                                        None => ()
                                    match field
                                        == "data" =>
                                            match has_data
                                                true =>
                                                    data = data + "\n" + value
                                                false =>
                                                    data = value
                                            has_data = true
                                        == "event" =>
                                            event = value
                                        == "id" =>
                                            id = value
                                        _ => ()
        return Ok(None)

    # Whatever body bytes have arrived, at least one (waiting for them if
    # none has). None at the end of the body.
    public sync fn read_some(timeout_ms: Int) -> Result(Option(Array(Byte)))
        Int: deadline = deadline_after(timeout_ms)
        loop
            match body.len() > 0
                true =>
                    Array(Byte): out = body
                    body = []
                    return Ok(Some(out))
                false => ()
            match ended
                true => return Ok(None)
                false => ()
            fill(deadline, timeout_ms) bail

    # The rest of the body, until its end; `timeout_ms` bounds the whole
    # call here, not each piece.
    public sync fn read_rest(timeout_ms: Int) -> Result(Array(Byte))
        Int: deadline = deadline_after(timeout_ms)
        loop
            match ended
                true => break
                false => ()
            fill(deadline, timeout_ms) bail
        Array(Byte): out = body
        body = []
        return Ok(out)

    # Drops the connection, at the end or before it; reads after it
    # return None. Closing twice is harmless.
    public sync fn close() -> ()
        match closed
            true => return ()
            false => ()
        closed = true
        ended = true
        body = []
        raw = []
        match tcp
            Some(c: TcpConnection) =>
                c.close()
            None => ()
        match tls
            Some(c: TlsConnection) =>
                c.close()
            None => ()
        return ()

    # Reads the status line and headers (open_stream), and sets the body
    # framing from them; bytes past the headers go through it.
    sync fn read_head(method: String, deadline: Int, timeout_ms: Int) -> Result(())
        loop
            match find_header_end(raw)
                Some(sep: Int) => break
                None => ()
            match raw.len() > MAX_HEAD_BYTES
                true => return Err(HttpError("malformed HTTP response (headers over " + (MAX_HEAD_BYTES as String) + " bytes)"))
                false => ()
            Int: wait = 0
            match deadline > 0
                true =>
                    wait = deadline - os.time.monotonic_millis()
                    match wait <= 0
                        true => return Err(timed_out_head(timeout_ms))
                        false => ()
                false => ()
            Array(Byte): got = recv_with(wait)
            match got.len() == 0
                true =>
                    match deadline > 0 and os.time.monotonic_millis() >= deadline
                        true => return Err(timed_out_head(timeout_ms))
                        false => return Err(HttpError("connection closed before the response headers"))
                false =>
                    raw = raw.concat(got)
        Int: sep = find_header_end(raw) bail fn() => HttpError("malformed HTTP response (no header terminator)")
        Array(String): lines = core.strings.split(core.bytes.to_string(raw.copy(0, sep)), "\r\n")
        raw = raw.copy(sep + 4, raw.len())
        code = parse_status(lines.get(0)) bail fn() => HttpError("malformed HTTP status line")
        Option(Int): length = None
        Int: i = 1
        loop
            match i >= lines.len()
                true => break
                false => ()
            match parse_header_line(lines.get(i))
                Some(h: HttpHeader) =>
                    match core.strings.equals_ignore_case(h.name, "Content-Length")
                        true =>
                            match h.value as Int
                                Ok(n: Int) =>
                                    length = Some(n)
                                Err(bad: String) =>
                                    return Err(HttpError("malformed Content-Length: " + h.value))
                        false => ()
                    hdrs.append(h)
                None => ()
            i = i + 1
        match method == "HEAD" or code == 204 or code == 304 or (code >= 100 and code < 200)
            true =>
                framing = FRAMING_NONE
                ended = true
                raw = []
                return Ok(())
            false => ()
        pending = raw.len() > 0
        match is_chunked_response(hdrs)
            true =>
                framing = FRAMING_CHUNKED
                return Ok(())
            false => ()
        match length
            Some(n: Int) =>
                framing = FRAMING_LENGTH
                content_left = n
                match n <= 0
                    true =>
                        ended = true
                        raw = []
                        pending = false
                    false => ()
                return Ok(())
            None =>
                framing = FRAMING_CLOSE
                return Ok(())

    # One read from the connection, through the body framing. Err when
    # `deadline` passes first, or when the peer closes before the end the
    # framing declared.
    sync fn fill(deadline: Int, timeout_ms: Int) -> Result(())
        match closed
            true =>
                ended = true
                return Ok(())
            false => ()
        match pending
            true =>
                pending = false
                return decode()
            false => ()
        Int: wait = 0
        match deadline > 0
            true =>
                wait = deadline - os.time.monotonic_millis()
                match wait <= 0
                    true => return Err(read_timed_out(timeout_ms))
                    false => ()
            false => ()
        Array(Byte): got = recv_with(wait)
        match got.len() == 0
            true =>
                match deadline > 0 and os.time.monotonic_millis() >= deadline
                    true => return Err(read_timed_out(timeout_ms))
                    false => ()
                # The peer closed.
                ended = true
                match framing == FRAMING_CLOSE or framing == FRAMING_NONE
                    true => return Ok(())
                    false => return Err(HttpError("connection closed before the end of the response body"))
            false =>
                raw = raw.concat(got)
                return decode()

    # wait > 0: at most that many ms; otherwise blocking.
    sync fn recv_with(wait: Int) -> Array(Byte)
        match tcp
            Some(c: TcpConnection) =>
                c.set_recv_timeout(wait)
                return c.recv_bytes(65536)
            None => ()
        match tls
            Some(c: TlsConnection) =>
                c.set_recv_timeout(wait)
                return c.recv_bytes(65536)
            None => ()
        Array(Byte): none = []
        return none

    # Moves what `raw` holds through the body framing into `body`.
    sync fn decode() -> Result(())
        match framing
            == FRAMING_CLOSE =>
                body = body.concat(raw)
                raw = []
                return Ok(())
            == FRAMING_LENGTH =>
                Int: take = core.math.min_int(content_left, raw.len())
                body = body.concat(raw.copy(0, take))
                raw = []
                content_left = content_left - take
                match content_left == 0
                    true =>
                        ended = true
                    false => ()
                return Ok(())
            == FRAMING_CHUNKED => return decode_chunks()
            _ =>
                raw = []
                return Ok(())

    sync fn decode_chunks() -> Result(())
        loop
            match ended
                true =>
                    raw = []
                    return Ok(())
                false => ()
            match chunk_state
                == CHUNK_SIZE =>
                    match find_crlf(raw, 0)
                        None =>
                            match raw.len() > MAX_FRAMING_LINE
                                true => return Err(HttpError("malformed chunked body: chunk-size line too long"))
                                false => return Ok(())
                        Some(e: Int) =>
                            String: size_line = core.bytes.to_string(raw.copy(0, e))
                            match core.strings.index_of(size_line, ";")
                                Some(sp: Int) =>
                                    size_line = size_line.substring(0, sp)
                                None => ()
                            size_line = core.strings.trim(size_line)
                            match size_line.len() == 0 or not is_hex(size_line)
                                true => return Err(HttpError("malformed chunked body: bad chunk size '" + size_line + "'"))
                                false => ()
                            raw = raw.copy(e + 2, raw.len())
                            chunk_left = parse_hex(size_line)
                            match chunk_left == 0
                                true =>
                                    chunk_state = CHUNK_TRAILER
                                false =>
                                    chunk_state = CHUNK_DATA
                == CHUNK_DATA =>
                    Int: take = core.math.min_int(chunk_left, raw.len())
                    match take == 0
                        true => return Ok(())
                        false => ()
                    body = body.concat(raw.copy(0, take))
                    raw = raw.copy(take, raw.len())
                    chunk_left = chunk_left - take
                    match chunk_left == 0
                        true =>
                            chunk_state = CHUNK_CRLF
                        false => ()
                == CHUNK_CRLF =>
                    match raw.len() < 2
                        true => return Ok(())
                        false => ()
                    match (raw.get(0) as Int) == 13 and (raw.get(1) as Int) == 10
                        true => ()
                        false => return Err(HttpError("malformed chunked body: no CRLF after a chunk's data"))
                    raw = raw.copy(2, raw.len())
                    chunk_state = CHUNK_SIZE
                _ =>
                    # Trailer lines, up to the empty one that ends the body.
                    match find_crlf(raw, 0)
                        None =>
                            match raw.len() > MAX_FRAMING_LINE
                                true => return Err(HttpError("malformed chunked body: trailer line too long"))
                                false => return Ok(())
                        Some(e: Int) =>
                            raw = raw.copy(e + 2, raw.len())
                            match e == 0
                                true =>
                                    ended = true
                                false => ()

sync fn find_newline(data: Array(Byte)) -> Option(Int)
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false => ()
        match (data.get(i) as Int) == 10
            true => return Some(i)
            false => ()
        i = i + 1
    return None

sync fn is_hex(s: String) -> Bool
    Int: i = 0
    loop
        match i >= s.len()
            true => break
            false => ()
        Int: c = s.byte_at(i)
        match (c >= 48 and c <= 57) or (c >= 97 and c <= 102) or (c >= 65 and c <= 70)
            true => ()
            false => return false
        i = i + 1
    return true

fn timed_out_head(timeout_ms: Int) -> HttpError
    return HttpError("timed out: no response headers within " + (timeout_ms as String) + " ms")

fn read_timed_out(timeout_ms: Int) -> HttpError
    return HttpError("timed out: nothing more of the response within " + (timeout_ms as String) + " ms")

# What's left of `deadline` as a timeout for a nested read: 0 (none) when
# there is no deadline, at least 1 ms otherwise.
fn time_left_or_none(deadline: Int) -> Int
    match deadline > 0
        true => return time_left(deadline)
        false => return 0

# Sends the request and returns once the status line and headers are in.
# `timeout_ms` bounds that part, connecting included (<= 0: none); the
# body is read with the stream's own reads. Any status is a stream: a 4xx
# or 5xx answer's body is read the same way.
public fn open_stream(method: String, url: String, headers: String, body: Array(Byte), timeout_ms: Int) -> Result(HttpStream)
    return open_stream_with(method, url, headers, body, HttpOptions(0, timeout_ms, ""))

# `open_stream` with options (HttpOptions).
public fn open_stream_with(method: String, url: String, headers: String, body: Array(Byte), options: HttpOptions) -> Result(HttpStream)
    UrlParts: parts = parse_url(url) bail fn() => HttpError("unsupported or missing scheme (expected http:// or https://): " + url)
    check_ca(parts, options) bail
    Int: timeout_ms = options.timeout_ms
    Int: deadline = deadline_after(timeout_ms)
    Array(Byte): req = build_request_bytes(method, parts.path, parts.host, headers, body)
    Array(Byte): empty = []
    match parts.scheme == "https"
        true =>
            TlsConnection: conn = open_tls(parts, options, deadline) bail
            conn.send_bytes(req)
            HttpStream: s = HttpStream(0, [], None, Some(conn), empty, empty, FRAMING_NONE, 0, CHUNK_SIZE, 0, false, false, false)
            return start_stream(s, method, deadline, timeout_ms)
        false =>
            TcpConnection: conn = open_tcp(parts, options.connect_ms, deadline) bail
            conn.send_bytes(req)
            HttpStream: s = HttpStream(0, [], Some(conn), None, empty, empty, FRAMING_NONE, 0, CHUNK_SIZE, 0, false, false, false)
            return start_stream(s, method, deadline, timeout_ms)

fn start_stream(s: HttpStream, method: String, deadline: Int, timeout_ms: Int) -> Result(HttpStream)
    match s.read_head(method, deadline, timeout_ms)
        Ok(u: ()) => return Ok(s)
        Err(e: HttpError) =>
            s.close()
            return Err(e)
