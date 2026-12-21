# sdk_http_no_close_test — regression test for a real hang found running
# `gcp.firestore` against a live Firestore emulator: the emulator's
# Netty-based HTTP/1.1 server answers a request fully (status line,
# headers including `Content-Length`, complete body) and then simply
# leaves the connection open, regardless of this client's own
# `Connection: close` request header. `net.http`'s `recv_all_tcp`/
# `recv_all_tls` used to read in a loop until the peer closed the
# connection, with no regard for `Content-Length` while reading — hanging
# forever the instant a real server didn't close promptly. See
# docs/status.md, "`net.http` read loop ignored `Content-Length`", for the
# full diagnostic trail (root-caused via `strace`, ruled out a
# request-construction bug via a ground-truth `curl` comparison, ruled out
# a partial-write bug via the exact `send()` byte count).
#
# This test reproduces the exact shape hermetically — no `gcloud`/real
# Firestore emulator required — with a tiny raw-socket server, written in
# Leonardo with net.tcp (a `future fn` beside the client; it used to be a
# Python script started through a POSIX shell, which Windows doesn't
# have), that answers completely and then deliberately keeps the
# connection open for SERVER_HOLD_OPEN_MS before closing it. A client that regressed to the
# old read-until-close behavior would still eventually get a correct
# response (this isn't a data-correctness test), but only after waiting
# out that whole delay — so the real assertion here is on ELAPSED TIME:
# a fixed client must return almost immediately once `Content-Length` is
# satisfied, long before the server's own delayed close.
module tests.sdk_http_no_close_test

import net.http
import net.tcp
import os.time
import core.bytes
import core.testing

# Below 32768, outside Linux's ephemeral port range: see the readiness
# handshake below for why that matters here.
const Int: PORT = 31842
const Int: SERVER_HOLD_OPEN_MS = 4000
const Int: CLIENT_MUST_RETURN_WITHIN_MS = 2000

# The server: answers one request completely, with Content-Length, and
# then keeps the connection open for SERVER_HOLD_OPEN_MS before closing.
future fn serve_one_without_closing(listener: TcpListener) -> Int
    match listener.accept()
        Ok(conn: TcpConnection) =>
            conn.recv_bytes(65536)
            String: body = "no-close-body"
            conn.send_bytes(core.bytes.from_string(
                "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: " + (body.len() as String) + "\r\n\r\n" + body))
            os.time.sleep_millis(SERVER_HOLD_OPEN_MS)
            conn.close()
            return 0
        Err(e: NetError) =>
            return 1

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # Listening before the client connects: no readiness handshake needed.
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("the server listens on " + (PORT as String) + ": " + e.message, false)
            t.print_summary("net.http recv_all_tcp stops at Content-Length even when the peer never closes")
            return t.failed
        Ok(listener: TcpListener) =>
            Promise(Int): server = serve_one_without_closing(listener)
            check_client(t)
            server.await()
            listener.close()

    t.print_summary("net.http recv_all_tcp stops at Content-Length even when the peer never closes")
    return t.failed

fn check_client(t: TestReport) -> ()
    Int: start_ms = os.time.monotonic_millis()
    Result(HttpResponse): resp = net.http.get("http://127.0.0.1:" + (PORT as String) + "/")
    Int: elapsed_ms = os.time.monotonic_millis() - start_ms

    match resp
        Ok(r: HttpResponse) =>
            t.assert_eq_int("status is 200", r.status, 200)
            t.assert_eq_string("body round-trips despite the peer never closing", core.bytes.to_string(r.body), "no-close-body")
            # The real regression check: a client that fell back to
            # read-until-close would take at least SERVER_HOLD_OPEN_MS.
            # A fixed client stops as soon as Content-Length is satisfied,
            # which on loopback is a matter of milliseconds.
            t.assert_true(
                "client returned in " + (elapsed_ms as String) + "ms without waiting for the peer to close (budget " + (CLIENT_MUST_RETURN_WITHIN_MS as String) + "ms)",
                elapsed_ms < CLIENT_MUST_RETURN_WITHIN_MS
            )
        Err(e: HttpError) =>
            t.assert_true("request failed: " + e.message, false)
    return ()
