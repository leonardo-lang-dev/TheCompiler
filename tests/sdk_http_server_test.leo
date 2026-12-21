# sdk_http_server_test.leo — end-to-end coverage for net.http_server (the
# server side of the HTTP/1.1 protocol, docs/status.md's "net.http_server"
# writeup), driven by `future fn` for concurrent connection handling and
# verified against the ALREADY-EXISTING net.http CLIENT — real interop
# between the two independently-written halves of the same protocol, not
# a hand-rolled test client that could share the server's own bugs.
#
# The accept loop + per-connection dispatch below is exactly the
# boilerplate net.http_server's own header comment says an application
# must write itself (future fn call sites only resolve same-module, and
# can't take a closure argument yet) — this file doubles as the
# reference example for that pattern.
module tests.sdk_http_server_test

import net.tcp
import net.http
import net.http_server
import core.strings
import core.bytes
import core.testing

const Int: PORT = 59124

fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/"
        true =>
            return net.http_server.text_response(200, "hello from leonardo")
        false =>
            match core.strings.starts_with(req.path, "/echo/")
                true =>
                    String: name = req.path.substring(6, req.path.len())
                    return net.http_server.text_response(200, "echo: " + name)
                false =>
                    match req.path == "/query"
                        true =>
                            Array(QueryParam): params = net.http_server.parse_query(req.query)
                            match net.http_server.query_param(params, "x")
                                Some(v: String) =>
                                    return net.http_server.text_response(200, "x=" + v)
                                None =>
                                    return net.http_server.text_response(200, "no x")
                        false =>
                            match req.path == "/echo-body"
                                true =>
                                    return net.http_server.text_response(200, "body: " + core.bytes.to_string(req.body))
                                false =>
                                    return net.http_server.not_found()

# One connection: parse the request, route it, write the response. This
# IS the `future fn` — the accept loop below moves on to the next
# `.accept()` immediately after dispatch, never blocking on a slow or
# slow-to-respond client.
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

# Wraps net.http.get so the concurrency proof below can dispatch several
# real HTTP requests at once — `future fn` here proves the CLIENT side
# doesn't need to serialize either, on top of proving the server side.
future fn fetch(url: String) -> Result(HttpResponse)
    return net.http.get(url)

future fn fetch_post(url: String, body: String) -> Result(HttpResponse)
    return net.http.post(url, body)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            # 5 connections total: 3 concurrent requests below + 2 for the
            # sequenced requests that follow them.
            #
            # Three concurrent requests: the point here is server and
            # client correctness under concurrency. More concurrent
            # requests than workers (the pool grows past the core count
            # when future fns block in real I/O) is
            # tests/sdk_http_concurrency_test.leo's job. An earlier note
            # here said 4 concurrent fetches hung on a 4-core machine; that
            # no longer reproduces (see docs/status.md, "Not reproducible:
            # the net.http 'sibling-bail deadlock'").
            Promise(()): server = accept_loop(listener, 5)

            String: base = "http://127.0.0.1:" + (PORT as String)

            # ── Concurrency proof: three real HTTP requests dispatched at
            # once (all three Promises created before any is awaited) —
            # exercises net.http_server.read_request/write_response
            # running concurrently across the worker pool, and net.http
            # (the client) doing the same for the requests themselves. ──
            Promise(Result(HttpResponse)): p1 = fetch(base + "/")
            Promise(Result(HttpResponse)): p2 = fetch(base + "/echo/leonardo")
            Promise(Result(HttpResponse)): p3 = fetch(base + "/does-not-exist")

            Result(Result(HttpResponse)): r1 = p1.await()
            Result(Result(HttpResponse)): r2 = p2.await()
            Result(Result(HttpResponse)): r3 = p3.await()

            match r1
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("GET / status", resp.status, 200)
                            t.assert_true("GET / body", core.strings.contains(core.bytes.to_string(resp.body), "hello from leonardo"))
                        Err(e: HttpError) =>
                            t.assert_true("GET / http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("GET / future did not error", false)

            match r2
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("GET /echo/leonardo status", resp.status, 200)
                            t.assert_true("GET /echo/leonardo body", core.strings.contains(core.bytes.to_string(resp.body), "echo: leonardo"))
                        Err(e: HttpError) =>
                            t.assert_true("GET /echo/leonardo http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("GET /echo/leonardo future did not error", false)

            match r3
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("GET /does-not-exist status is 404", resp.status, 404)
                        Err(e: HttpError) =>
                            t.assert_true("GET /does-not-exist http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("GET /does-not-exist future did not error", false)

            # ── Sequenced (not concurrent — see the worker-pool comment
            # above): a query-string GET, proving parse_query/query_param
            # work end to end. ──
            Result(Result(HttpResponse)): r4 = fetch(base + "/query?x=42").await()
            match r4
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("GET /query?x=42 status", resp.status, 200)
                            t.assert_true("GET /query?x=42 body reflects query param", core.strings.contains(core.bytes.to_string(resp.body), "x=42"))
                        Err(e: HttpError) =>
                            t.assert_true("GET /query?x=42 http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("GET /query?x=42 future did not error", false)

            # ── Sequenced: POST with a body, proving request-body reading
            # (Content-Length framed) works end to end too. ──
            Result(Result(HttpResponse)): r5 = fetch_post(base + "/echo-body", "hello, server").await()
            match r5
                Ok(inner: Result(HttpResponse)) =>
                    match inner
                        Ok(resp: HttpResponse) =>
                            t.assert_eq_int("POST /echo-body status", resp.status, 200)
                            t.assert_true("POST /echo-body reflects request body", core.strings.contains(core.bytes.to_string(resp.body), "body: hello, server"))
                        Err(e: HttpError) =>
                            t.assert_true("POST /echo-body http-level error: " + e.message, false)
                Err(_) =>
                    t.assert_true("POST /echo-body future did not error", false)

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.http_server (real HTTP/1.1, real net.http client interop, future fn concurrency)")
    return t.failed
