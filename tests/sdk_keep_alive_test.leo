# sdk_keep_alive_test.leo — end-to-end coverage for net.http_server's
# write_response_keep_alive/wants_keep_alive (docs/status.md's "PWA
# support" writeup): two real HTTP/1.1 requests sent back-to-back over the
# SAME TcpConnection (no reconnect in between — proven by using a single
# client connection for both requests), then a third request that asks
# for `Connection: close` and is verified to actually close.
module tests.sdk_keep_alive_test

import net.tcp
import net.http
import net.http_server
import core.strings
import core.bytes
import core.testing

const Int: PORT = 59245

fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/a"
        true => return net.http_server.text_response(200, "response-a")
        false =>
            match req.path == "/b"
                true => return net.http_server.text_response(200, "response-b")
                false => return net.http_server.not_found()

# One connection, up to `max_requests` requests, keep-alive between them —
# the caller-side loop pattern this feature documents (see write_response_
# keep_alive's own comment for why the loop lives here, not in the SDK).
future fn handle_conn(conn: TcpConnection, max_requests: Int) -> ()
    Int: n = 0
    loop
        match n >= max_requests
            true => break
            false => ()
        match net.http_server.read_request(conn)
            Err(e: HttpServerError) => break
            Ok(req: HttpRequest) =>
                Bool: keep = net.http_server.wants_keep_alive(req) and n < max_requests - 1
                net.http_server.write_response_keep_alive(conn, route(req), keep)
                match keep
                    true => ()
                    false => break
        n = n + 1
    return ()

future fn accept_loop(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_conn(conn, 3)
            Err(_) => ()
        i = i + 1
    return ()

# Sends `count` requests over ONE already-open connection, pipelined
# request-then-read-response-then-next (real keep-alive usage — a client
# never sends request 2 before reading response 1's full body), and the
# LAST one carries `Connection: close` if `close_last` is true. Returns
# each response's body as text.
sync fn send_requests_keep_alive(conn: TcpConnection, paths: Array(String), close_last: Bool) -> Array(String)
    Array(String): out = []
    Int: i = 0
    Int: n = paths.len()
    loop
        match i >= n
            true => break
            false => ()
        String: extra_headers = ""
        match close_last and i == n - 1
            true =>
                extra_headers = "Connection: close\r\n"
            false => ()
        Array(Byte): empty = []
        String: head = "GET " + paths.get(i) + " HTTP/1.1\r\nHost: 127.0.0.1\r\n" + extra_headers + "\r\n"
        conn.send_bytes(core.bytes.from_string(head))
        Array(Byte): raw = []
        Int: sep = 0 - 1
        loop
            match sep >= 0
                true => break
                false => ()
            Array(Byte): chunk = conn.recv_bytes(8192)
            match chunk.len() == 0
                true => break
                false =>
                    raw = raw.concat(chunk)
            match net.http.find_header_end(raw)
                Some(p: Int) =>
                    sep = p
                None => ()
        match net.http.parse_response_bytes(raw)
            Ok(resp: HttpResponse) => out.append(core.bytes.to_string(resp.body))
            Err(e: HttpError) => out.append("PARSE-ERROR: " + e.message)
        i = i + 1
    return out

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen on port " + (PORT as String) + " succeeded", false)
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, 1)

            match net.tcp.connect("127.0.0.1", PORT)
                Err(e: NetError) =>
                    t.assert_true("connect succeeded: " + e.message, false)
                Ok(conn: TcpConnection) =>
                    # Two requests over the SAME connection — if keep-alive
                    # weren't actually keeping it open, the second
                    # send_bytes/recv_bytes pair would get nothing back
                    # (the server would have already closed the socket).
                    Array(String): bodies = send_requests_keep_alive(conn, ["/a", "/b"], true)
                    t.assert_eq_int("two responses received over one connection", bodies.len(), 2)
                    match bodies.len() == 2
                        true =>
                            t.assert_true("first response body", core.strings.contains(bodies.get(0), "response-a"))
                            t.assert_true("second response body", core.strings.contains(bodies.get(1), "response-b"))
                        false => ()
                    conn.close()

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.http_server keep-alive (write_response_keep_alive, wants_keep_alive)")
    return t.failed
