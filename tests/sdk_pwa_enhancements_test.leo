# sdk_pwa_enhancements_test.leo — coverage for the three small PWA gaps
# closed alongside the earlier WebSocket/HTTP-keep-alive/gzip work: Range
# requests / 206 Partial Content, the Service-Worker-Allowed header, and
# brotli Content-Encoding (docs/status.md's "PWA support — remaining
# gaps, deliberately deferred" section named the first two explicitly;
# brotli was raised separately). Pure-function unit coverage first (fast,
# exact edge cases: suffix ranges, unsatisfiable ranges, malformed
# headers), then a real end-to-end network round trip through
# net.http_server + net.http — same accept-loop/future-fn pattern
# tests/sdk_http_server_test.leo already established.
module tests.sdk_pwa_enhancements_test

import net.tcp
import net.http
import net.http_server
import core.strings
import core.bytes
import core.compress
import core.testing

const Int: PORT = 59137

# Deterministic, fully-known 200-byte body ("0123456789" x 20) — every
# byte's expected value is just its index mod 10, so a Range slice's
# exact content is trivial to assert against without a separate fixture.
fn range_asset_body() -> Array(Byte)
    return core.bytes.from_string(core.strings.repeat("0123456789", 20))

fn compress_asset_body() -> Array(Byte)
    return core.bytes.from_string(core.strings.repeat("leonardo pwa static asset content ", 60))

fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/range-asset"
        true =>
            Array(HttpHeader): headers = [net.http_server.header("Content-Type", "text/plain")]
            HttpResponse: full = HttpResponse(200, headers, range_asset_body())
            return net.http_server.range_response(req, full)
        false =>
            match req.path == "/sw.js"
                true =>
                    Array(HttpHeader): headers = [
                        net.http_server.header("Content-Type", "text/javascript; charset=utf-8"),
                        net.http_server.service_worker_allowed_header("/")
                    ]
                    return HttpResponse(200, headers, core.bytes.from_string("// service worker"))
                false =>
                    match req.path == "/compress-asset"
                        true =>
                            Array(HttpHeader): headers = [net.http_server.header("Content-Type", "text/plain")]
                            HttpResponse: full = HttpResponse(200, headers, compress_asset_body())
                            return net.http_server.maybe_compress(req, full)
                        false =>
                            return net.http_server.not_found()

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_one(conn)
            Err(_) => ()
        i = i + 1
    return ()

future fn fetch_with_headers(url: String, headers: String) -> Result(HttpResponse)
    Array(Byte): empty = []
    return net.http.request("GET", url, headers, empty)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Pure-function unit coverage: parsing, satisfiability, extraction,
    # brotli round-trip — no sockets, exact edge cases. ──────────────────
    Int: total = 200

    match net.http_server.parse_range_header("bytes=0-4", total)
        Some(r: ByteRange) =>
            t.assert_eq_int("bytes=0-4 first", r.first, 0)
            t.assert_eq_int("bytes=0-4 last", r.last, 4)
        None =>
            t.assert_true("bytes=0-4 parses", false)

    match net.http_server.parse_range_header("bytes=195-", total)
        Some(r: ByteRange) =>
            t.assert_eq_int("bytes=195- first", r.first, 195)
            t.assert_eq_int("bytes=195- last", r.last, 199)
        None =>
            t.assert_true("bytes=195- parses", false)

    match net.http_server.parse_range_header("bytes=-10", total)
        Some(r: ByteRange) =>
            t.assert_eq_int("bytes=-10 first", r.first, 190)
            t.assert_eq_int("bytes=-10 last", r.last, 199)
        None =>
            t.assert_true("bytes=-10 parses", false)

    # Overshooting end -> clamped, not rejected (RFC 7233 §2.1).
    match net.http_server.parse_range_header("bytes=0-99999", total)
        Some(r: ByteRange) =>
            t.assert_eq_int("bytes=0-99999 clamped last", r.last, 199)
        None =>
            t.assert_true("bytes=0-99999 parses (clamped)", false)

    # Oversized suffix -> clamped to the whole resource, not rejected.
    match net.http_server.parse_range_header("bytes=-99999", total)
        Some(r: ByteRange) =>
            t.assert_eq_int("bytes=-99999 clamped first", r.first, 0)
            t.assert_eq_int("bytes=-99999 clamped last", r.last, 199)
        None =>
            t.assert_true("bytes=-99999 parses (clamped)", false)

    match net.http_server.parse_range_header("not a range", total)
        None => t.assert_true("garbage header does not parse", true)
        Some(r: ByteRange) => t.assert_true("garbage header does not parse", false)

    match net.http_server.parse_range_header("bytes=0-4,10-14", total)
        None => t.assert_true("multi-range header does not parse (out of scope)", true)
        Some(r: ByteRange) => t.assert_true("multi-range header does not parse (out of scope)", false)

    match net.http_server.parse_range_header("0-4", total)
        None => t.assert_true("missing bytes= prefix does not parse", true)
        Some(r: ByteRange) => t.assert_true("missing bytes= prefix does not parse", false)

    # A range that PARSES but starts past EOF is unsatisfiable, distinct
    # from a header that couldn't parse at all.
    match net.http_server.parse_range_header("bytes=500-600", total)
        Some(r: ByteRange) =>
            t.assert_false("bytes=500-600 is unsatisfiable against a 200-byte body", net.http_server.range_is_satisfiable(r, total))
        None =>
            t.assert_true("bytes=500-600 parses (as unsatisfiable, not malformed)", false)

    t.assert_true("bytes=0-4 is satisfiable", net.http_server.range_is_satisfiable(ByteRange(0, 4), total))

    # ── core.compress.brotli/unbrotli round-trip. ───────────────────────
    Array(Byte): sample = core.bytes.from_string(core.strings.repeat("brotli round trip check ", 40))
    Array(Byte): compressed = core.compress.brotli(sample)
    t.assert_true("brotli output is smaller than input for a compressible payload", compressed.len() < sample.len())
    Array(Byte): decompressed = core.compress.unbrotli(compressed)
    t.assert_eq_string("brotli round-trips", core.bytes.to_string(decompressed), core.bytes.to_string(sample))

    # ── Service-Worker-Allowed header helper. ───────────────────────────
    HttpHeader: sw_header = net.http_server.service_worker_allowed_header("/")
    t.assert_eq_string("Service-Worker-Allowed header name", sw_header.name, "Service-Worker-Allowed")
    t.assert_eq_string("Service-Worker-Allowed header value", sw_header.value, "/")

    # ── Real end-to-end network round trip. ─────────────────────────────
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, 6)
            String: base = "http://127.0.0.1:" + (PORT as String)

            # 206 with a satisfiable range, correct Content-Range and the
            # exact sliced bytes.
            Result(Result(HttpResponse)): r1 = fetch_with_headers(base + "/range-asset", "Range: bytes=0-4\r\n").await()
            match r1
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("Range 0-4 status is 206", resp.status, 206)
                            t.assert_eq_string("Range 0-4 body", core.bytes.to_string(resp.body), "01234")
                            match net.http_server.find_header(resp.headers, "Content-Range")
                                Some(cr: String) =>
                                    t.assert_eq_string("Range 0-4 Content-Range", cr, "bytes 0-4/200")
                                None =>
                                    t.assert_true("Range 0-4 has a Content-Range header", false)
                        Err(e: HttpError) =>
                            t.assert_true("Range 0-4 http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("Range 0-4 future did not error", false)

            # No Range header -> ordinary 200, but advertising Accept-Ranges.
            Result(Result(HttpResponse)): r2 = fetch_with_headers(base + "/range-asset", "").await()
            match r2
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("no Range status is 200", resp.status, 200)
                            t.assert_eq_int("no Range body is the full 200 bytes", resp.body.len(), 200)
                            match net.http_server.find_header(resp.headers, "Accept-Ranges")
                                Some(ar: String) =>
                                    t.assert_eq_string("Accept-Ranges advertised", ar, "bytes")
                                None =>
                                    t.assert_true("Accept-Ranges header present on 200", false)
                        Err(e: HttpError) =>
                            t.assert_true("no Range http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("no Range future did not error", false)

            # Well-formed but out-of-bounds range -> 416, with the
            # `bytes */total` Content-Range RFC 7233 §4.4 asks for.
            Result(Result(HttpResponse)): r3 = fetch_with_headers(base + "/range-asset", "Range: bytes=500-600\r\n").await()
            match r3
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("out-of-bounds Range status is 416", resp.status, 416)
                            match net.http_server.find_header(resp.headers, "Content-Range")
                                Some(cr: String) =>
                                    t.assert_eq_string("416 Content-Range", cr, "bytes */200")
                                None =>
                                    t.assert_true("416 has a Content-Range header", false)
                        Err(e: HttpError) =>
                            t.assert_true("out-of-bounds Range http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("out-of-bounds Range future did not error", false)

            # Service worker script carries Service-Worker-Allowed.
            Result(Result(HttpResponse)): r4 = fetch_with_headers(base + "/sw.js", "").await()
            match r4
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            match net.http_server.find_header(resp.headers, "Service-Worker-Allowed")
                                Some(sa: String) =>
                                    t.assert_eq_string("sw.js Service-Worker-Allowed", sa, "/")
                                None =>
                                    t.assert_true("sw.js has Service-Worker-Allowed", false)
                        Err(e: HttpError) =>
                            t.assert_true("sw.js http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("sw.js future did not error", false)

            # br preferred over gzip when both are advertised.
            Result(Result(HttpResponse)): r5 = fetch_with_headers(base + "/compress-asset", "Accept-Encoding: gzip, deflate, br\r\n").await()
            match r5
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            match net.http_server.find_header(resp.headers, "Content-Encoding")
                                Some(ce: String) =>
                                    t.assert_eq_string("compress-asset prefers br", ce, "br")
                                None =>
                                    t.assert_true("compress-asset has Content-Encoding", false)
                            Array(Byte): decoded = core.compress.unbrotli(resp.body)
                            t.assert_eq_string("compress-asset br body decodes correctly", core.bytes.to_string(decoded), core.bytes.to_string(compress_asset_body()))
                        Err(e: HttpError) =>
                            t.assert_true("compress-asset http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("compress-asset future did not error", false)

            # gzip still works standalone (no regression to the existing
            # negotiation path when a client doesn't advertise br).
            Result(Result(HttpResponse)): r6 = fetch_with_headers(base + "/compress-asset", "Accept-Encoding: gzip\r\n").await()
            match r6
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            match net.http_server.find_header(resp.headers, "Content-Encoding")
                                Some(ce: String) =>
                                    t.assert_eq_string("compress-asset falls back to gzip", ce, "gzip")
                                None =>
                                    t.assert_true("compress-asset has Content-Encoding (gzip fallback)", false)
                        Err(e: HttpError) =>
                            t.assert_true("compress-asset gzip http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("compress-asset gzip future did not error", false)

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("PWA enhancements: Range/206, Service-Worker-Allowed, brotli")
    return t.failed
