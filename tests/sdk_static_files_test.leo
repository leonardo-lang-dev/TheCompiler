# sdk_static_files_test.leo — end-to-end coverage for net.http_server's
# static-file-serving additions (percent_decode/is_safe_relative_path/
# mime_type_for/serve_static, plus etag_of/not_modified once phase 4 lands
# — docs/status.md's "PWA support" writeup). Builds its own fixture
# directory with os.fs, under os.fs.temp_dir(), so it runs the same on
# Linux and Windows (self-contained, like every other tests/sdk_*.leo
# file — no external setup step).
module tests.sdk_static_files_test

import net.http
import net.http_server
import core.strings
import core.bytes
import core.testing
import os.fs

fn write_fixture(root: String, rel: String, content: String) -> ()
    match os.fs.open_write(root + rel)
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(content))
            f.close()
        Err(e: IOError) => ()
    return ()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    String: root = os.fs.temp_dir() + "/leo_static_files_test_fixture"
    os.fs.remove_all(root)
    os.fs.mkdir_all(root + "/assets")
    write_fixture(root, "/index.html", "<html>hello pwa</html>")
    write_fixture(root, "/manifest.webmanifest", "{\"name\":\"leo-pwa\"}")
    write_fixture(root, "/assets/app.js", "console.log(1)")
    write_fixture(root, "/assets/app.css", "body{color:red}")
    write_fixture(root, "/icon.png", "not-a-real-png-but-bytes-are-bytes")

    # ── mime_type_for ──────────────────────────────────────────────────
    t.assert_eq_string("mime .html", net.http_server.mime_type_for("/index.html"), "text/html; charset=utf-8")
    t.assert_eq_string("mime .js", net.http_server.mime_type_for("/assets/app.js"), "text/javascript; charset=utf-8")
    t.assert_eq_string("mime .css", net.http_server.mime_type_for("/assets/app.css"), "text/css; charset=utf-8")
    t.assert_eq_string("mime .webmanifest", net.http_server.mime_type_for("/manifest.webmanifest"), "application/manifest+json")
    t.assert_eq_string("mime .png", net.http_server.mime_type_for("/icon.png"), "image/png")
    t.assert_eq_string("mime unknown extension", net.http_server.mime_type_for("/no.ext.here.xyz"), "application/octet-stream")
    t.assert_eq_string("mime no extension at all", net.http_server.mime_type_for("/noext"), "application/octet-stream")

    # ── percent_decode ─────────────────────────────────────────────────
    t.assert_eq_string("percent_decode plain", net.http_server.percent_decode("/assets/app.js"), "/assets/app.js")
    t.assert_eq_string("percent_decode %2e%2e", net.http_server.percent_decode("/%2e%2e/etc/passwd"), "/../etc/passwd")
    t.assert_eq_string("percent_decode %20", net.http_server.percent_decode("/a%20b"), "/a b")

    # ── is_safe_relative_path ──────────────────────────────────────────
    t.assert_true("safe: plain path", net.http_server.is_safe_relative_path("/assets/app.js"))
    t.assert_true("unsafe: dotdot segment", not net.http_server.is_safe_relative_path("/../etc/passwd"))
    t.assert_true("unsafe: embedded dotdot", not net.http_server.is_safe_relative_path("/assets/../../etc/passwd"))
    t.assert_true("unsafe: not rooted", not net.http_server.is_safe_relative_path("assets/app.js"))
    t.assert_true("unsafe: empty", not net.http_server.is_safe_relative_path(""))

    # ── serve_static ────────────────────────────────────────────────────
    HttpResponse: r1 = net.http_server.serve_static(root, "/index.html")
    t.assert_eq_int("serve_static /index.html status", r1.status, 200)
    t.assert_eq_string("serve_static /index.html body", core.bytes.to_string(r1.body), "<html>hello pwa</html>")
    match net.http_server.find_header(r1.headers, "Content-Type")
        Some(ct: String) => t.assert_eq_string("serve_static /index.html Content-Type", ct, "text/html; charset=utf-8")
        None => t.assert_true("serve_static /index.html has Content-Type", false)

    HttpResponse: r2 = net.http_server.serve_static(root, "/assets/app.js")
    t.assert_eq_int("serve_static /assets/app.js status", r2.status, 200)
    t.assert_eq_string("serve_static /assets/app.js body", core.bytes.to_string(r2.body), "console.log(1)")

    HttpResponse: r3 = net.http_server.serve_static(root, "/does-not-exist.js")
    t.assert_eq_int("serve_static missing file is 404", r3.status, 404)

    HttpResponse: r4 = net.http_server.serve_static(root, "/../etc/passwd")
    t.assert_eq_int("serve_static traversal attempt is 404", r4.status, 404)

    HttpResponse: r5 = net.http_server.serve_static(root, "/%2e%2e/etc/passwd")
    t.assert_eq_int("serve_static percent-encoded traversal attempt is 404", r5.status, 404)

    HttpResponse: r6 = net.http_server.serve_static(root, "/assets")
    t.assert_eq_int("serve_static directory (not a file) is 404", r6.status, 404)

    # ── etag_of / serve_static_cached / not_modified ───────────────────
    Array(HttpHeader): no_headers = []
    Array(Byte): no_body = []
    HttpRequest: req1 = HttpRequest("GET", "/index.html", "", "HTTP/1.1", no_headers, no_body)
    HttpResponse: c1 = net.http_server.serve_static_cached(root, req1, 3600)
    t.assert_eq_int("serve_static_cached first request status", c1.status, 200)
    String: etag = ""
    match net.http_server.find_header(c1.headers, "ETag")
        Some(v: String) =>
            etag = v
        None => t.assert_true("serve_static_cached response has an ETag", false)
    t.assert_true("ETag is non-empty", etag.len() > 0)
    match net.http_server.find_header(c1.headers, "Cache-Control")
        Some(cc: String) => t.assert_eq_string("Cache-Control value", cc, "max-age=3600")
        None => t.assert_true("serve_static_cached response has Cache-Control", false)

    Array(HttpHeader): inm_headers = [net.http_server.header("If-None-Match", etag)]
    HttpRequest: req2 = HttpRequest("GET", "/index.html", "", "HTTP/1.1", inm_headers, no_body)
    HttpResponse: c2 = net.http_server.serve_static_cached(root, req2, 3600)
    t.assert_eq_int("serve_static_cached If-None-Match round-trip status is 304", c2.status, 304)
    t.assert_eq_int("serve_static_cached 304 has no body", c2.body.len(), 0)

    Array(HttpHeader): stale_inm_headers = [net.http_server.header("If-None-Match", "\"stale-value\"")]
    HttpRequest: req3 = HttpRequest("GET", "/index.html", "", "HTTP/1.1", stale_inm_headers, no_body)
    HttpResponse: c3 = net.http_server.serve_static_cached(root, req3, 3600)
    t.assert_eq_int("serve_static_cached stale If-None-Match still gets 200", c3.status, 200)

    t.print_summary("net.http_server static-file serving (percent_decode, traversal guard, MIME, serve_static, ETag/Cache-Control)")
    return t.failed
