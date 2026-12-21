# net.http_server — the server side of the SAME HTTP/1.1 protocol
# net.http already speaks as a client, written in Leonardo on top of
# net.tcp (the socket syscalls Leonardo genuinely can't do itself).
#
# This module owns exactly two things: parsing a request off a
# TcpConnection (`read_request`) and serializing a response onto one
# (`write_response`) — request-line + header + Content-Length/chunked
# body handling, mirroring net.http's own response-side parsing.
# Byte-level primitives that don't care which direction the bytes came
# from (CRLF scanning, header-line splitting, chunk decoding) are reused
# directly from net.http rather than duplicated — see that module's own
# header comment for the list of things it exports `public` specifically
# for this reuse.
#
# What this module does NOT provide: an accept-loop or a "pass me your
# handler function" `serve(port, handler)` entry point. Two real
# constraints in the language as it stands today make that impossible to
# offer as a clean, generic library call:
#   1. `future fn` call sites only resolve against a function declared in
#      THE SAME MODULE (see docs/leonardo-spec.md's "Deferred execution"
#      — a documented v1 gap for cross-module future fn dispatch).
#   2. A `future fn` argument that's a closure/function value has no
#      defined cross-thread clone (compiler/src/codegen.rs's
#      `emit_deep_clone_ptr` has no `Fn` case) — so this module can't
#      even accept your handler as a plain `fn(HttpRequest) -> HttpResponse`
#      parameter and future-dispatch it internally.
# The accept loop and its `future fn` per-connection handler are
# therefore boilerplate YOUR module writes (a handful of lines — see
# tests/sdk_http_server_test.leo for a real, working one), calling
# straight into `read_request`/`write_response` here for the protocol
# work. This is the same shape tests/sdk_tcp_chat_test.leo already
# proved out for the future fn feature itself.
#
# Connection handling: `Connection: close` always — every response this
# module writes closes the connection afterward (no keep-alive, no
# pipelining). Deliberately out of scope for v1: keeping a connection
# open across multiple requests adds real complexity (idle timeouts,
# knowing where one request's body ends and the next request line
# begins under pipelining) for no benefit to the concurrency story this
# module exists to prove — `future fn` already means N connections don't
# serialize regardless of whether each one is single-shot or persistent.
module net.http_server

import net.tcp
import net.connection
import net.http
import core.bytes
import core.strings
import core.binary
import crypto.encoding
import crypto.hashing
import os.fs
import core.compress

public type HttpRequest(method: String, path: String, query: String, version: String, headers: Array(HttpHeader), body: Array(Byte))
public type HttpServerError(message: String)
type RequestLine(method: String, path: String, query: String, version: String)
public type QueryParam(key: String, value: String)
public type ByteRange(first: Int, last: Int)

# ── Status line reason phrases (RFC 7231 §6.1 + a few common extras) ──
public fn reason_phrase(status: Int) -> String
    match status
        200 => return "OK"
        201 => return "Created"
        202 => return "Accepted"
        204 => return "No Content"
        301 => return "Moved Permanently"
        302 => return "Found"
        304 => return "Not Modified"
        400 => return "Bad Request"
        401 => return "Unauthorized"
        403 => return "Forbidden"
        404 => return "Not Found"
        405 => return "Method Not Allowed"
        409 => return "Conflict"
        413 => return "Payload Too Large"
        415 => return "Unsupported Media Type"
        429 => return "Too Many Requests"
        500 => return "Internal Server Error"
        501 => return "Not Implemented"
        502 => return "Bad Gateway"
        503 => return "Service Unavailable"
        _   => return "Unknown"

# ── Response construction helpers ──────────────────────────────────────

public fn header(name: String, value: String) -> HttpHeader
    return HttpHeader(name, value)

# Plain-text/generic body response, no extra headers.
public fn text_response(status: Int, body: String) -> HttpResponse
    Array(HttpHeader): headers = [header("Content-Type", "text/plain; charset=utf-8")]
    return HttpResponse(status, headers, core.bytes.from_string(body))

public fn json_response(status: Int, body: String) -> HttpResponse
    Array(HttpHeader): headers = [header("Content-Type", "application/json")]
    return HttpResponse(status, headers, core.bytes.from_string(body))

public fn response_with_headers(status: Int, headers: Array(HttpHeader), body: String) -> HttpResponse
    return HttpResponse(status, headers, core.bytes.from_string(body))

public fn not_found() -> HttpResponse
    return text_response(404, "Not Found")

# ── Static-file serving (PWA support: manifest.json/service-worker.js/JS
# bundle/CSS/images, docs/status.md) ───────────────────────────────────

# Decodes "%XX" escapes in a raw request path/query — nothing in
# net.http/net.http_server did this before (req.path was always used raw),
# which would make a naive traversal guard on `..` bypassable via its
# percent-encoded form ("%2e%2e%2f"). Must run before any traversal check.
public sync fn percent_decode(s: String) -> String
    Array(Byte): out = []
    Int: n = s.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        Int: b = s.byte_at(i)
        match b == 37 and i + 2 < n
            true =>
                Int: hi = crypto.encoding.hex_value(s.byte_at(i + 1))
                Int: lo = crypto.encoding.hex_value(s.byte_at(i + 2))
                out.append(((hi << 4) | lo) as Byte)
                i = i + 3
            false =>
                out.append(b as Byte)
                i = i + 1
    return core.bytes.to_string(out)

# Rejects anything that isn't a plain, rooted, traversal-free path: must
# start with "/", no ".." path segment (checked on the ALREADY percent-
# decoded path — a caller passing a still-encoded path defeats this), no
# embedded NUL. Deliberately conservative (rejects rather than tries to
# "normalize" a path with a ".." in it) — a static-file server has no
# legitimate reason to walk above its own root.
#
# The NUL check is a manual byte scan, not `core.strings.contains(p, "\0")`
# — found while building this that a `"\0"` string LITERAL has length 0 in
# this runtime (String appears to be C-string-backed somewhere in the
# pipeline, truncating at the embedded NUL before length is ever computed),
# so that contains() call is silently equivalent to `contains(p, "")`,
# which is vacuously true for every string — a real runtime gap, not
# something fixable from this SDK-only pass; worth a compiler/runtime
# follow-up (docs/status.md), worked around here at the byte level instead.
public fn is_safe_relative_path(p: String) -> Bool
    match p.len() == 0 or p.byte_at(0) != 47
        true => return false
        false => ()
    Int: n = p.len()
    Int: j = 0
    loop
        match j >= n
            true => break
            false => ()
        match p.byte_at(j) == 0
            true => return false
            false => ()
        j = j + 1
    Array(String): segments = core.strings.split(p, "/")
    Int: i = 0
    loop
        match i >= segments.len()
            true => break
            false => ()
        match segments.get(i) == ".."
            true => return false
            false => ()
        i = i + 1
    return true

# Extension -> Content-Type, covering the set a PWA's built output
# actually needs (index.html, the JS bundle, manifest.json, a service
# worker, icons/fonts). `match ext` on string-literal arms (`gen_str_match`,
# compiler/src/codegen.rs) rather than the sequential equality chain this
# function originally shipped with — codegen didn't lower
# `Pattern::Literal(Lit::Str(_))` at the time this was first written (the
# parser had always accepted it; codegen's fallback was still "match
# pattern not yet supported"), fixed since for the REST protocol's own
# string-literal HTTP-method matching (docs/status.md). No pattern
# alternation (`"js" | "mjs" =>`) exists in the grammar, so extensions
# that share a MIME type get one arm each with identical bodies rather
# than a combined pattern.
public fn mime_type_for(path: String) -> String
    String: ext = ""
    match core.strings.last_index_of(path, ".")
        Some(p: Int) =>
            ext = core.strings.to_lower(path.substring(p + 1, path.len()))
        None => ()
    match ext
        "html" => return "text/html; charset=utf-8"
        "htm" => return "text/html; charset=utf-8"
        "js" => return "text/javascript; charset=utf-8"
        "mjs" => return "text/javascript; charset=utf-8"
        "css" => return "text/css; charset=utf-8"
        "json" => return "application/json"
        "webmanifest" => return "application/manifest+json"
        "png" => return "image/png"
        "jpg" => return "image/jpeg"
        "jpeg" => return "image/jpeg"
        "svg" => return "image/svg+xml"
        "ico" => return "image/x-icon"
        "woff" => return "font/woff"
        "woff2" => return "font/woff2"
        "wasm" => return "application/wasm"
        "txt" => return "text/plain; charset=utf-8"
        _ => return "application/octet-stream"

# Serves `request_path` (as received in HttpRequest.path — NOT yet
# percent-decoded) from underneath `root_dir`. 404 for anything missing,
# a directory, or that fails the traversal guard — deliberately the same
# response for all three, so a probing client can't distinguish "doesn't
# exist" from "rejected as unsafe". Reads the whole file in one shot
# (os.fs.File.read_all — fine for PWA-sized assets; streaming a huge file
# is out of scope here) and builds the HttpResponse directly via its
# constructor (its fields are public — it's a `type`, not an `interface`)
# rather than through response_with_headers, whose body param is String
# and would corrupt binary assets (images, fonts, wasm).
public fn serve_static(root_dir: String, request_path: String) -> HttpResponse
    String: decoded = percent_decode(request_path)
    match is_safe_relative_path(decoded)
        false => return not_found()
        true => ()
    String: full_path = root_dir + decoded
    match os.fs.exists(full_path) and not os.fs.is_dir(full_path)
        false => return not_found()
        true =>
            match os.fs.open_read(full_path)
                Err(e: IOError) => return not_found()
                Ok(f: File) =>
                    Array(Byte): body = f.read_all()
                    f.close()
                    Array(HttpHeader): headers = [header("Content-Type", mime_type_for(decoded))]
                    return HttpResponse(200, headers, body)

# ── Cache validation (ETag / Cache-Control / If-None-Match) ───────────

# sha256 (crypto.hashing) → hex (crypto.encoding), wrapped in quotes per
# RFC 7232 §2.3's ETag syntax. Strong by construction (content-derived,
# not weak/"W/"-prefixed) — fine for a static asset, which is exactly what
# this is for.
public fn etag_of(body: Array(Byte)) -> String
    return "\"" + crypto.encoding.to_hex(crypto.hashing.sha256(body)) + "\""

public fn not_modified() -> HttpResponse
    Array(HttpHeader): headers = []
    Array(Byte): empty = []
    return HttpResponse(304, headers, empty)

public fn cache_control_header(max_age_secs: Int) -> HttpHeader
    return header("Cache-Control", "max-age=" + (max_age_secs as String))

# A service worker script's own default scope is the directory it's
# served from (e.g. /js/sw.js can only control /js/*) — this header lets
# it claim a broader scope (typically "/", the whole origin) per the
# Service Workers spec §"Service-Worker-Allowed". Composable/opt-in like
# cache_control_header above: only the caller serving the SW script
# itself knows to add it, serve_static has no notion of "this particular
# asset is a service worker".
public fn service_worker_allowed_header(scope: String) -> HttpHeader
    return header("Service-Worker-Allowed", scope)

# Wraps serve_static with ETag computation, an `If-None-Match` short-
# circuit to 304 (no body), and a default Cache-Control — kept as a
# separate, opt-in layer rather than baked into serve_static itself (a
# caller not needing caching, or wanting a different max-age/no
# Cache-Control at all, isn't forced into this one policy). Only applies
# on a 200 — a 404 has nothing to validate against.
public fn serve_static_cached(root_dir: String, req: HttpRequest, max_age_secs: Int) -> HttpResponse
    HttpResponse: resp = serve_static(root_dir, req.path)
    match resp.status == 200
        false => return resp
        true =>
            String: etag = etag_of(resp.body)
            match find_header(req.headers, "If-None-Match")
                Some(inm: String) =>
                    match inm == etag
                        true => return not_modified()
                        false => ()
                None => ()
            # `[].concat(resp.headers)` — NOT `resp.headers.concat([...])` —
            # is deliberate: `resp` is a plain function-argument alias (only
            # assignment/return/ctor-args/box are documented CLONE points,
            # docs/ownership.md — an ordinary argument is not), and
            # Array.concat can grow its RECEIVER's own buffer in place via
            # its slack capacity (leo_array.h's "deque-style slack").
            # Calling concat with resp.headers as the RECEIVER risks
            # mutating the CALLER's own array through this alias (found
            # building maybe_gzip below, where it did exactly that to a
            # caller-held HttpResponse — see that function's own comment).
            # A fresh `[]` has no other referencer, so it's always safe as
            # the receiver; resp.headers is only ever read here, never
            # mutated.
            Array(HttpHeader): headers = []
            headers = headers.concat(resp.headers)
            headers = headers.concat([header("ETag", etag), cache_control_header(max_age_secs)])
            return HttpResponse(200, headers, resp.body)

# ── gzip Content-Encoding (core.compress.gzip, runtime/gzip_ops.c —
# real RFC 1952 framing, NOT the bespoke cluster-wire codec
# core.compress.compress/decompress uses) ──────────────────────────────

# Only compresses when the request actually asked for gzip AND the body
# clears a small threshold (compressing a handful of bytes wastes more
# CPU than it saves on the wire). Deliberately opt-in/composable rather
# than folded into serve_static/serve_static_cached themselves — a caller
# serving an already-compressed asset (.png, .wasm) shouldn't be forced to
# pay a wasted compress pass on something that won't shrink; serve_static
# doesn't know the asset's nature, the caller does.
const Int: GZIP_MIN_BODY_BYTES = 1024

public fn maybe_gzip(req: HttpRequest, resp: HttpResponse) -> HttpResponse
    match resp.body.len() < GZIP_MIN_BODY_BYTES
        true => return resp
        false => ()
    match find_header(req.headers, "Accept-Encoding")
        None => return resp
        Some(ae: String) =>
            match core.strings.contains(ae, "gzip")
                false => return resp
                true =>
                    # `[].concat(resp.headers)`, not `resp.headers.concat(
                    # [...])` — real bug found building this: `resp` here
                    # is an ordinary function-argument ALIAS of whatever
                    # HttpResponse the caller holds (argument passing is
                    # not a documented clone point, docs/ownership.md), and
                    # Array.concat can grow its RECEIVER's buffer in place
                    # via its slack capacity. Calling concat with
                    # resp.headers as the receiver silently appended
                    # "Content-Encoding: gzip" onto the CALLER's own
                    # HttpResponse too — reproduced with two sequential
                    # maybe_gzip calls sharing one HttpResponse, the second
                    # (correctly not-gzip'd) response coming back with a
                    # phantom Content-Encoding header from the first call.
                    # See serve_static_cached's own copy of this comment —
                    # same fix, same root cause.
                    Array(HttpHeader): headers = []
                    headers = headers.concat(resp.headers)
                    headers = headers.concat([header("Content-Encoding", "gzip")])
                    return HttpResponse(resp.status, headers, core.compress.gzip(resp.body))

# ── br Content-Encoding (core.compress.brotli, runtime/brotli_ops.c) ──
#
# Prefers brotli over gzip when the client's Accept-Encoding advertises
# both (the common case for a modern browser: smaller output for the same
# asset, at the same one-shot-compress cost this module already pays for
# gzip). Kept as a SEPARATE function from maybe_gzip rather than folding
# br support into it — maybe_gzip's existing behavior (and its exact
# "gzip if asked, else pass through" contract) stays untouched for
# existing callers; a caller wanting br-with-gzip-fallback negotiation
# calls maybe_compress instead. Same GZIP_MIN_BODY_BYTES threshold and
# the same `[].concat(resp.headers)`-not-`resp.headers.concat([...])`
# aliasing guard as maybe_gzip above (identical root cause: `resp` is an
# ordinary argument alias, not a clone point).
public fn maybe_compress(req: HttpRequest, resp: HttpResponse) -> HttpResponse
    match resp.body.len() < GZIP_MIN_BODY_BYTES
        true => return resp
        false => ()
    match find_header(req.headers, "Accept-Encoding")
        None => return resp
        Some(ae: String) =>
            match core.strings.contains(ae, "br")
                true =>
                    Array(HttpHeader): headers = []
                    headers = headers.concat(resp.headers)
                    headers = headers.concat([header("Content-Encoding", "br")])
                    return HttpResponse(resp.status, headers, core.compress.brotli(resp.body))
                false =>
                    match core.strings.contains(ae, "gzip")
                        false => return resp
                        true =>
                            Array(HttpHeader): headers = []
                            headers = headers.concat(resp.headers)
                            headers = headers.concat([header("Content-Encoding", "gzip")])
                            return HttpResponse(resp.status, headers, core.compress.gzip(resp.body))

# ── Range requests / 206 Partial Content (RFC 7233) ────────────────────
#
# Single range only (`bytes=X-Y`, `bytes=X-`, `bytes=-N`) — a request
# naming multiple comma-separated ranges would need a multipart/
# byteranges response body, real scope beyond what a PWA's own use cases
# (service-worker Cache API against a large asset, resuming an
# interrupted fetch) need; RFC 7233 explicitly permits a server to treat
# such a request as if the Range header were absent, which is exactly
# what parse_range_header below does (returns None, range_response then
# serves the ordinary full 200).

# Parses ONLY the syntax — a numerically valid ByteRange with `last`
# clamped to `total_len - 1` if it overshoots (RFC 7233 §2.1: a byte-
# range-spec whose last-byte-pos exceeds the resource length is NOT an
# error, it's clamped). Returns None for anything this module doesn't
# attempt to serve piecemeal: no "bytes=" prefix, a comma (multi-range),
# or non-numeric parts. Deliberately does NOT reject an out-of-bounds
# `first` here — that's a distinct outcome (416, not "ignore the
# header"), decided by range_is_satisfiable below once the caller has
# both the parsed range and knows this isn't just malformed input.
#
# Fields/locals are named `first`/`last` (RFC 7233's own "first-byte-pos"
# /"last-byte-pos" terms), not `start`/`end` — `start` is a reserved
# keyword (stream lifecycle control, `s.start`/docs/leonardo-spec.md's
# "Deferred execution"), and using it as a plain identifier here fails
# to parse.
public fn parse_range_header(value: String, total_len: Int) -> Option(ByteRange)
    match core.strings.starts_with(value, "bytes=")
        false => return None
        true => ()
    String: spec = value.substring(6, value.len())
    match core.strings.contains(spec, ",")
        true => return None
        false => ()
    Int: dash = 0
    match core.strings.index_of(spec, "-")
        None => return None
        Some(p: Int) =>
            dash = p
    String: first_s = spec.substring(0, dash)
    String: last_s = spec.substring(dash + 1, spec.len())

    match first_s == ""
        true => return parse_suffix_range(last_s, total_len)
        false => ()

    Int: first = 0
    match first_s as Int
        Err(e: String) => return None
        Ok(n: Int) =>
            first = n

    match last_s == ""
        true => return Some(ByteRange(first, total_len - 1))
        false => ()

    Int: last = 0
    match last_s as Int
        Err(e: String) => return None
        Ok(n: Int) =>
            last = n
    match last >= total_len
        true =>
            last = total_len - 1
        false => ()
    return Some(ByteRange(first, last))

# `bytes=-N` — "the last N bytes". N itself is clamped against total_len
# (asking for more trailing bytes than the resource has just means "the
# whole thing", not an error — same RFC 7233 §2.1 clamping rule as the
# `last` overshoot case above).
fn parse_suffix_range(n_str: String, total_len: Int) -> Option(ByteRange)
    Int: n = 0
    match n_str as Int
        Err(e: String) => return None
        Ok(v: Int) =>
            n = v
    match n <= 0 or total_len <= 0
        true => return None
        false => ()
    Int: first = total_len - n
    match first < 0
        true =>
            first = 0
        false => ()
    return Some(ByteRange(first, total_len - 1))

# The syntax/semantics split parse_range_header's own header comment
# describes: a range that parsed fine but doesn't fit the actual
# resource (stale range from a previous, differently-sized version of
# the file; a naive client probing past EOF) is "unsatisfiable" — RFC
# 7233 §4.4 wants a 416 for this, distinct from a malformed header
# (which this module ignores and serves the full resource instead).
public fn range_is_satisfiable(r: ByteRange, total_len: Int) -> Bool
    return r.first >= 0 and r.first < total_len and r.first <= r.last

# Manual get()/append() loop, not body.slice(first) — slice() takes only
# a single `from` argument (tail slice to the end, sdk-runtime.md's own
# "Slice caveat") and returns a borrowing view sharing the source
# array's buffer; this needs a bounded [first, last] COPY, and the same
# aliasing-safety reasoning already documented on core.datatype.Vector's
# insert()/remove_at() (manual rebuild, not slice()+concat()) applies
# here just as much.
fn extract_range(body: Array(Byte), first: Int, last: Int) -> Array(Byte)
    Array(Byte): out = Array.with_capacity(last - first + 1)
    Int: i = first
    loop
        match i > last
            true => break
            false => ()
        out.append(body.get(i))
        i = i + 1
    return out

# Composable, opt-in — same shape as maybe_gzip/maybe_compress above:
# only applies to a 200 (nothing to range against on a 404), always
# advertises `Accept-Ranges: bytes` on a 200 so a client knows ranging
# is available even on a request that didn't ask for one this time, and
# turns a present `Range` header into either a 206 (satisfiable), a 416
# (parsed fine, out of bounds), or a pass-through 200 (couldn't parse —
# RFC 7233 permits treating this as if Range were absent). Call this
# AFTER serve_static/serve_static_cached and BEFORE maybe_compress —
# ranging the already-compressed bytes would make the range mean byte
# offsets into the compressed stream, not the resource, which is not
# what a client asking for a byte range of the real asset wants.
public fn range_response(req: HttpRequest, resp: HttpResponse) -> HttpResponse
    match resp.status == 200
        false => return resp
        true => ()
    Array(HttpHeader): base_headers = []
    base_headers = base_headers.concat(resp.headers)
    base_headers = base_headers.concat([header("Accept-Ranges", "bytes")])

    match find_header(req.headers, "Range")
        None => return HttpResponse(200, base_headers, resp.body)
        Some(rv: String) =>
            match parse_range_header(rv, resp.body.len())
                None => return HttpResponse(200, base_headers, resp.body)
                Some(r: ByteRange) =>
                    match range_is_satisfiable(r, resp.body.len())
                        false =>
                            Array(HttpHeader): unsat_headers = []
                            unsat_headers = unsat_headers.concat(base_headers)
                            unsat_headers = unsat_headers.concat([header("Content-Range", "bytes */" + (resp.body.len() as String))])
                            Array(Byte): empty = []
                            return HttpResponse(416, unsat_headers, empty)
                        true =>
                            Array(Byte): ranged_body = extract_range(resp.body, r.first, r.last)
                            Array(HttpHeader): range_headers = []
                            range_headers = range_headers.concat(base_headers)
                            range_headers = range_headers.concat([header("Content-Range", "bytes " + (r.first as String) + "-" + (r.last as String) + "/" + (resp.body.len() as String))])
                            return HttpResponse(206, range_headers, ranged_body)

# ── Request-side header lookup (case-insensitive, RFC 7230 §3.2) ──────
public fn find_header(headers: Array(HttpHeader), name: String) -> Option(String)
    Int: i = 0
    loop
        match i >= headers.len()
            true => break
            false => ()
        HttpHeader: h = headers.get(i)
        match core.strings.equals_ignore_case(h.name, name)
            true  => return Some(h.value)
            false => ()
        i = i + 1
    return None

public fn content_length_of(headers: Array(HttpHeader)) -> Int
    match find_header(headers, "Content-Length")
        None => return 0
        Some(v: String) =>
            String: trimmed = core.strings.trim(v)
            Result(Int): parsed = trimmed as Int
            return parsed otherwise 0

# ── HTTP request-smuggling guards (RFC 9112 §6.3/§7.3.3) ───────────────
#
# `content_length_of`/`is_chunked_response` above (and net.http's own copy
# of the latter) are deliberately lenient — they're also the client-side
# response parser's own primitives, where being forgiving about a real
# server's slightly-imperfect framing is the right default. Request-side
# framing is the opposite: this server deciding leniently, while some
# other front-end proxy in the same deployment decides differently about
# the SAME bytes, is exactly the CL.TE/TE.CL/CL.CL request-smuggling
# primitive (RFC 9112 §6.3 calls the ambiguous cases below out by name and
# says a recipient "MUST treat it as an unrecoverable error" precisely
# because of this). `read_request`/`read_request_tls` use these two
# stricter checks instead of the lenient ones above for that reason.

# Rejects a request with more than one Content-Length header outright —
# not just ones that disagree. RFC 9112 §6.3 only requires rejecting
# DIFFERING duplicate values; a well-behaved client never sends a
# duplicate Content-Length at all, so treating any duplicate as an error
# closes the ambiguity completely rather than trusting this parser's own
# first-match tie-break to agree with whatever a front-end proxy in front
# of this server does with the same duplicate.
public fn validated_content_length(headers: Array(HttpHeader)) -> Result(Int)
    Int: count = 0
    String: value = ""
    Int: i = 0
    loop
        match i >= headers.len()
            true => break
            false => ()
        HttpHeader: h = headers.get(i)
        match core.strings.equals_ignore_case(h.name, "Content-Length")
            true =>
                count = count + 1
                value = h.value
            false => ()
        i = i + 1
    match count
        0 => return Ok(0)
        1 =>
            match core.strings.trim(value) as Int
                Err(bad: String) => return Err(HttpServerError("invalid Content-Length value: '" + value + "'"))
                Ok(n: Int) =>
                    match n < 0
                        true => return Err(HttpServerError("negative Content-Length"))
                        false => return Ok(n)
        _ => return Err(HttpServerError("multiple Content-Length headers in request"))

# Combines every Transfer-Encoding header present (RFC 9110 §5.3: multiple
# fields with the same name are equivalent to one comma-joined value) and
# requires "chunked" be present exactly once, as the LAST encoding in the
# list — RFC 9112 §7.3.3's own requirement, since a body-length
# determination that depends on decoding an encoding this SDK doesn't
# implement (or on chunked appearing anywhere but last) can't be relied
# on to match what any other HTTP-speaking device in front of this server
# would decide. Ok(false) means no Transfer-Encoding header at all (the
# ordinary case); Err means the declaration is ambiguous or malformed and
# the request MUST be rejected rather than guessed at.
public fn transfer_encoding_is_chunked(headers: Array(HttpHeader)) -> Result(Bool)
    String: combined = ""
    Bool: found = false
    Int: i = 0
    loop
        match i >= headers.len()
            true => break
            false => ()
        HttpHeader: h = headers.get(i)
        match core.strings.equals_ignore_case(h.name, "Transfer-Encoding")
            true =>
                match found
                    true =>
                        combined = combined + "," + h.value
                    false =>
                        combined = h.value
                        found = true
            false => ()
        i = i + 1
    match found
        false => return Ok(false)
        true =>
            Array(String): tokens = core.strings.split(combined, ",")
            Int: n = tokens.len()
            match n == 0
                true => return Ok(false)
                false => ()
            String: last = core.strings.trim(tokens.get(n - 1))
            match core.strings.equals_ignore_case(last, "chunked")
                false => return Err(HttpServerError("Transfer-Encoding present but 'chunked' is not the final encoding"))
                true =>
                    Int: j = 0
                    loop
                        match j >= n - 1
                            true => break
                            false => ()
                        match core.strings.equals_ignore_case(core.strings.trim(tokens.get(j)), "chunked")
                            true => return Err(HttpServerError("'chunked' transfer-coding applied more than once"))
                            false => ()
                        j = j + 1
                    return Ok(true)

# ── Query string ("?a=1&b=2") ──────────────────────────────────────────

public fn parse_query(query: String) -> Array(QueryParam)
    Array(QueryParam): result = []
    match query.len() == 0
        true => return result
        false => ()
    Array(String): pairs = core.strings.split(query, "&")
    Int: i = 0
    loop
        match i >= pairs.len()
            true => break
            false => ()
        String: pair = pairs.get(i)
        match core.strings.index_of(pair, "=")
            Some(ep: Int) =>
                result.append(QueryParam(pair.substring(0, ep), pair.substring(ep + 1, pair.len())))
            None =>
                match pair.len() > 0
                    true  => result.append(QueryParam(pair, ""))
                    false => ()
        i = i + 1
    return result

public fn query_param(params: Array(QueryParam), key: String) -> Option(String)
    Int: i = 0
    loop
        match i >= params.len()
            true => break
            false => ()
        QueryParam: p = params.get(i)
        match p.key == key
            true  => return Some(p.value)
            false => ()
        i = i + 1
    return None

# ── Request-line parsing: "METHOD /path?query HTTP/1.1" ───────────────

public fn parse_request_line(line: String) -> Option(RequestLine)
    Array(String): parts = core.strings.split_whitespace(line)
    match parts.len() != 3
        true => return None
        false =>
            String: raw_path = parts.get(1)
            String: path = raw_path
            String: query = ""
            match core.strings.index_of(raw_path, "?")
                Some(qp: Int) =>
                    path = raw_path.substring(0, qp)
                    query = raw_path.substring(qp + 1, raw_path.len())
                None => ()
            return Some(RequestLine(parts.get(0), path, query, parts.get(2)))

# Each recv_bytes() request is capped at 65536 bytes rather than the
# full remaining `n - result.len()` — requesting the whole remaining
# target on every partial read makes leo_tls_recv/leo_tcp_recv
# allocate a buffer close to the full remaining size on EVERY
# iteration, an O(n²) allocation-volume cliff for a large `n` (a real
# request body, not the small headers this used to only ever see —
# see docs/status.md's write-up on cluster.rpc.recv_exact, the sibling
# copy of this exact loop that this fix is mirrored from).
sync fn recv_exact(conn: TcpConnection, n: Int) -> Array(Byte)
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

# Same chunk-framing walk as net.http.decode_chunked, but only checks
# whether `data` already contains a full, terminated chunked body (ends
# in a zero-size chunk) instead of materializing the decoded bytes —
# used while still accumulating a chunked REQUEST body, where (unlike a
# response read until connection close) the client keeps the connection
# open waiting for our response, so "read until EOF" never terminates.
public fn chunked_body_complete(data: Array(Byte)) -> Bool
    Int: pos = 0
    Int: n = data.len()
    Bool: result = false
    loop
        match pos >= n
            true => break
            false => ()
        match net.http.find_crlf(data, pos)
            None => break
            Some(line_end: Int) =>
                String: size_line = core.bytes.to_string(data.copy(pos, line_end))
                String: size_str = size_line
                match core.strings.index_of(size_line, ";")
                    Some(sp: Int) =>
                        size_str = size_line.substring(0, sp)
                    None => ()
                Int: chunk_size = net.http.parse_hex(size_str)
                match chunk_size == 0
                    true =>
                        result = true
                        break
                    false =>
                        Int: data_end = line_end + 2 + chunk_size + 2
                        match data_end > n
                            true => break
                            false =>
                                pos = data_end
    return result

# Bound on how much a chunked request body can grow while we're still
# accumulating it — a malformed or hostile peer that never sends a
# terminating zero-size chunk would otherwise grow this without limit.
const Int: MAX_CHUNKED_BODY_BYTES = 16777216

sync fn read_chunked_body(conn: TcpConnection, initial: Array(Byte)) -> Array(Byte)
    Array(Byte): buf = initial
    loop
        match chunked_body_complete(buf)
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

# Reads and parses one full HTTP request off `conn`: request line,
# headers, and body (Content-Length- or chunked-framed). Reads the
# header block incrementally (recv_bytes is a single, possibly-short
# `recv()` — runtime/tcp_ops.c — so a request line + headers can arrive
# split across several reads) using net.http.find_header_end the same
# way net.http's own response parser locates the header/body boundary,
# except here we don't yet know the body's length, so any bytes read
# past the separator in the same chunk are the START of the body, not
# discarded.
public sync fn read_request(conn: TcpConnection) -> Result(HttpRequest)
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
                    match parse_request_line(lines.get(0))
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
                            Bool: is_chunked = transfer_encoding_is_chunked(headers) bail
                            match is_chunked
                                true =>
                                    # RFC 9112 §6.3: a request declaring BOTH
                                    # Transfer-Encoding: chunked AND Content-Length
                                    # is the classic CL.TE/TE.CL request-smuggling
                                    # primitive — reject outright rather than
                                    # silently preferring one (a front-end proxy
                                    # in front of this server disagreeing about
                                    # which one governs framing is exactly the bug).
                                    match find_header(headers, "Content-Length")
                                        Some(_) => return Err(HttpServerError("request has both Content-Length and Transfer-Encoding: chunked"))
                                        None => ()
                                    Array(Byte): body = read_chunked_body(conn, leftover)
                                    return Ok(HttpRequest(rl.method, rl.path, rl.query, rl.version, headers, body))
                                false =>
                                    Int: clen = validated_content_length(headers) bail
                                    Array(Byte): body = leftover
                                    match body.len() < clen
                                        true  =>
                                            body = body.concat(recv_exact(conn, clen - body.len()))
                                        false =>
                                            body = body.copy(0, clen)
                                    return Ok(HttpRequest(rl.method, rl.path, rl.query, rl.version, headers, body))

# Serializes and sends `resp` on `conn`, then always closes it
# (`Connection: close` — see this module's own header comment). Adds
# Content-Length automatically; `resp.headers` is sent as-is on top of
# that (a caller-supplied Content-Type/Content-Length would just
# duplicate/override at the receiving end's discretion — callers should
# not set Content-Length themselves).
# `conn: Sendable` (net.connection), not `TcpConnection` — structural
# interface conformance (docs/leonardo-spec.md's "Structural
# conformance") means this accepts ANY connection-shaped type, most
# notably `net.tls.TlsConnection` too. This used to be TcpConnection-only,
# with net.https_server carrying a byte-for-byte duplicate
# `write_response_tls(conn: TlsConnection, ...)` — that duplicate is gone;
# https_server callers now call this function directly.
public sync fn write_response(conn: Sendable, resp: HttpResponse) -> ()
    String: head = "HTTP/1.1 " + (resp.status as String) + " " + reason_phrase(resp.status) + "\r\n"
    head = head + "Content-Length: " + (resp.body.len() as String) + "\r\n"
    head = head + "Connection: close\r\n"
    Int: i = 0
    loop
        match i >= resp.headers.len()
            true => break
            false => ()
        HttpHeader: h = resp.headers.get(i)
        head = head + h.name + ": " + h.value + "\r\n"
        i = i + 1
    head = head + "\r\n"
    Array(Byte): head_bytes = core.bytes.from_string(head)
    conn.send_bytes(head_bytes.concat(resp.body))
    conn.close()
    return ()

# ── HTTP keep-alive (PWA support: a shell load makes a dozen-plus asset
# requests — one fresh TCP/TLS handshake per request is real, avoidable
# cost) ─────────────────────────────────────────────────────────────────
#
# Additive, not a replacement for write_response above (`Connection:
# close`, unconditional) — existing callers are unaffected. When
# `keep_open` is true, sends `Connection: keep-alive` and does NOT close
# `conn`; the caller is then expected to loop calling `read_request` on
# the same connection. See this module's own header comment for why that
# loop lives in the CALLER (same `future fn`/cross-module reasons
# `read_request`/`write_response` themselves are boilerplate the caller
# assembles, not a library-provided `serve()`).
#
# Deliberate v1 limitation, not silently assumed away: no idle-timeout
# eviction. `TcpConnection.recv_bytes`/`TlsConnection.recv_bytes` have no
# timeout primitive (only `Cursor(T).read_timeout` does, wired through
# `TcpConnection.as_stream()` — TCP-only, `TlsConnection` has no
# `as_stream()` at all, see that method's own comment for the OpenSSL
# non-blocking gap). A caller-side per-connection request-count cap (the
# reference pattern this comment describes) bounds worst-case resource
# pinning without needing a new timeout primitive on both transports
# symmetrically; a real idle timeout is future work.
# `conn: Sendable` — same reasoning as `write_response` above; replaces
# the former TcpConnection-only signature and net.https_server's
# byte-for-byte duplicate `write_response_keep_alive_tls`.
public sync fn write_response_keep_alive(conn: Sendable, resp: HttpResponse, keep_open: Bool) -> ()
    String: head = "HTTP/1.1 " + (resp.status as String) + " " + reason_phrase(resp.status) + "\r\n"
    head = head + "Content-Length: " + (resp.body.len() as String) + "\r\n"
    match keep_open
        true  =>
            head = head + "Connection: keep-alive\r\n"
        false =>
            head = head + "Connection: close\r\n"
    Int: i = 0
    loop
        match i >= resp.headers.len()
            true => break
            false => ()
        HttpHeader: h = resp.headers.get(i)
        head = head + h.name + ": " + h.value + "\r\n"
        i = i + 1
    head = head + "\r\n"
    Array(Byte): head_bytes = core.bytes.from_string(head)
    conn.send_bytes(head_bytes.concat(resp.body))
    match keep_open
        true  => ()
        false => conn.close()
    return ()

# True unless the request explicitly asked to close the connection
# (`Connection: close`) — HTTP/1.1's own default is keep-alive, so
# anything else (header absent, or any other value) keeps the connection
# open. Callers combine this with their own request-count cap.
public fn wants_keep_alive(req: HttpRequest) -> Bool
    match find_header(req.headers, "Connection")
        Some(v: String) => return not core.strings.equals_ignore_case(core.strings.trim(v), "close")
        None => return true
