# sdk_gzip_test.leo — end-to-end coverage for core.compress.gzip/gunzip
# (real RFC 1952 framing, runtime/gzip_ops.c) and net.http_server.maybe_gzip
# (docs/status.md's "PWA support" writeup).
module tests.sdk_gzip_test

import core.compress
import core.strings
import core.bytes
import core.testing
import net.http
import net.http_server

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── core.compress.gzip / gunzip ─────────────────────────────────────
    String: msg = core.strings.repeat("the quick brown fox jumps over the lazy dog. ", 40)
    Array(Byte): original = core.bytes.from_string(msg)
    Array(Byte): compressed = core.compress.gzip(original)

    t.assert_true("gzip output starts with magic byte 0x1f", compressed.len() >= 2 and (compressed.get(0) as Int) == 31)
    t.assert_true("gzip output's second byte is 0x8b", compressed.len() >= 2 and (compressed.get(1) as Int) == 139)
    t.assert_true("gzip output is smaller than input for repetitive text", compressed.len() < original.len())

    Array(Byte): round_tripped = core.compress.gunzip(compressed)
    t.assert_eq_string("gunzip round-trips the original text", core.bytes.to_string(round_tripped), msg)

    Array(Byte): empty = []
    Array(Byte): empty_compressed = core.compress.gzip(empty)
    Array(Byte): empty_round_tripped = core.compress.gunzip(empty_compressed)
    t.assert_eq_int("gzip/gunzip round-trips empty input", empty_round_tripped.len(), 0)

    # gzip's own format must never be confused with (or accepted by) the
    # bespoke cluster-wire codec, and vice versa — the two are NOT
    # interchangeable, by design (see core.compress's own header comment).
    Array(Byte): wire_compressed = core.compress.compress(original)
    t.assert_true("wire-compress output is NOT gzip-magic-prefixed", not (wire_compressed.len() >= 2 and (wire_compressed.get(0) as Int) == 31 and (wire_compressed.get(1) as Int) == 139))

    # ── net.http_server.maybe_gzip ──────────────────────────────────────
    Array(HttpHeader): gzip_accept = [net.http_server.header("Accept-Encoding", "gzip, deflate, br")]
    Array(HttpHeader): no_accept = []
    Array(Byte): no_body = []
    HttpRequest: req_wants_gzip = HttpRequest("GET", "/big.js", "", "HTTP/1.1", gzip_accept, no_body)
    HttpRequest: req_no_gzip = HttpRequest("GET", "/big.js", "", "HTTP/1.1", no_accept, no_body)

    HttpResponse: big_resp = net.http_server.text_response(200, msg)
    HttpResponse: gz1 = net.http_server.maybe_gzip(req_wants_gzip, big_resp)
    t.assert_true("maybe_gzip compresses when Accept-Encoding: gzip is present and body is large enough", gz1.body.len() < big_resp.body.len())
    match net.http_server.find_header(gz1.headers, "Content-Encoding")
        Some(ce: String) => t.assert_eq_string("maybe_gzip sets Content-Encoding: gzip", ce, "gzip")
        None => t.assert_true("maybe_gzip response has Content-Encoding header", false)
    Array(Byte): gz1_round_tripped = core.compress.gunzip(gz1.body)
    t.assert_eq_string("maybe_gzip's compressed body decompresses back to the original", core.bytes.to_string(gz1_round_tripped), msg)

    HttpResponse: gz2 = net.http_server.maybe_gzip(req_no_gzip, big_resp)
    t.assert_eq_int("maybe_gzip leaves body untouched when client didn't ask for gzip", gz2.body.len(), big_resp.body.len())
    match net.http_server.find_header(gz2.headers, "Content-Encoding")
        Some(ce: String) => t.assert_true("no Content-Encoding when client didn't ask for gzip", false)
        None => ()

    HttpResponse: small_resp = net.http_server.text_response(200, "tiny")
    HttpResponse: gz3 = net.http_server.maybe_gzip(req_wants_gzip, small_resp)
    t.assert_eq_int("maybe_gzip skips compression for a body below the size threshold", gz3.body.len(), small_resp.body.len())

    t.print_summary("core.compress gzip/gunzip + net.http_server.maybe_gzip (real RFC 1952 framing)")
    return t.failed
