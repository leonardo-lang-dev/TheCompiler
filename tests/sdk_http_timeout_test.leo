# sdk_http_timeout_test — net.http.request_with_timeout (team report C1).
# net.http.request had no timeout: a team that wanted every call to
# another machine bounded rebuilt the request from net.tcp.connect,
# set_recv_timeout, build_request_bytes, is_response_complete and
# parse_response_bytes. request_with_timeout bounds the whole response
# with one deadline.
#
# A raw-socket server written in Leonardo (net.tcp, in a `future fn` beside
# the client; it used to be a Python script started through a POSIX
# shell) answers by path:
#   /full     the complete response at once
#   /silent   reads the request and never answers
#   /trickle  headers declaring 100 bytes, then one byte every 100 ms —
#             each read gets data well within any per-read timeout, so
#             only a deadline over the whole response stops it
#
# Connecting is covered by the same deadline:
#   PORT + 2  accepts and never says anything (a TLS handshake that
#             never completes), also a Leonardo server
#   PORT + 3  nothing listening: refused at once, not a timeout
# The unreachable host whose SYN goes unanswered (a full listen backlog,
# simulated with a Linux kernel behaviour) is in
# sdk_http_connect_blackhole_test.
module tests.sdk_http_timeout_test

import net.http
import net.tcp
import os.time
import core.bytes
import core.strings
import core.testing

const Int: PORT = 59843

fn url(path: String) -> String
    return "http://127.0.0.1:" + (PORT as String) + path

# The path of a raw HTTP request: the text between the first two spaces.
fn request_path(req: String) -> String
    Array(String): parts = core.strings.split(req, " ")
    match parts.len() >= 2
        true => return parts.get(1)
        false => return ""

# Waits until the client hangs up (recv returns nothing).
fn until_closed(conn: TcpConnection) -> ()
    loop
        match conn.recv_bytes(4096).len() == 0
            true => break
            false => ()
    return ()

# The client's requests come one at a time, so the server takes them one
# at a time: /silent and /trickle end when the client gives up and closes.
future fn serve_paths(listener: TcpListener, requests: Int) -> Int
    Int: served = 0
    loop
        match served >= requests
            true => break
            false => ()
        match listener.accept()
            Ok(conn: TcpConnection) =>
                String: path = request_path(core.bytes.to_string(conn.recv_bytes(65536)))
                match path
                    "/full" =>
                        conn.send_bytes(core.bytes.from_string("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nfull"))
                    "/silent" =>
                        until_closed(conn)
                    "/trickle" =>
                        conn.send_bytes(core.bytes.from_string("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n"))
                        Int: i = 0
                        loop
                            match i >= 60 or conn.send_bytes(core.bytes.from_string("x")) < 1
                                true => break
                                false => ()
                            os.time.sleep_millis(100)
                            i = i + 1
                    _ => ()
                conn.close()
            Err(e: NetError) =>
                return served
        served = served + 1
    return served

# PORT + 2: accepts `n` connections, one after the other, and never says
# anything on them.
future fn accept_and_stay_silent(listener: TcpListener, n: Int) -> Int
    Int: i = 0
    loop
        match i >= n
            true => return 0
            false => ()
        match listener.accept()
            Ok(conn: TcpConnection) =>
                until_closed(conn)
                conn.close()
            Err(e: NetError) =>
                return 1
        i = i + 1

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("the server listens on " + (PORT as String) + ": " + e.message, false)
            t.print_summary("net.http.request_with_timeout")
            return t.failed
        Ok(listener: TcpListener) =>
            match net.tcp.listen(PORT + 2)
                Err(e: NetError) =>
                    t.assert_true("the silent server listens on " + ((PORT + 2) as String) + ": " + e.message, false)
                Ok(mute: TcpListener) =>
                    # Five requests reach the path server: /full, /silent,
                    # /trickle, /silent again under a connect bound, and
                    # /full without a bound. The silent server takes two
                    # handshakes: request_with_timeout's and a connect
                    # bound's.
                    Promise(Int): paths = serve_paths(listener, 5)
                    Promise(Int): silent_server = accept_and_stay_silent(mute, 2)
                    check_client(t)
                    match paths.await()
                        Ok(n: Int) => t.assert_eq_int("the path server saw every request", n, 5)
                        Err(e: String) => t.assert_true("the path server finished: " + e, false)
                    silent_server.await()
                    mute.close()
            listener.close()
    t.print_summary("net.http.request_with_timeout")
    return t.failed

fn check_client(t: TestReport) -> ()
    Array(Byte): empty = []

    # A response well within the bound.
    match net.http.request_with_timeout("GET", url("/full"), "", empty, 2000)
        Ok(r: HttpResponse) =>
            t.assert_eq_int("full: status", r.status, 200)
            t.assert_eq_string("full: body", core.bytes.to_string(r.body), "full")
        Err(e: HttpError) =>
            t.assert_true("full: unexpected error " + e.message, false)

    # A server that never answers.
    Int: t0 = os.time.monotonic_millis()
    Result(HttpResponse): silent = net.http.request_with_timeout("GET", url("/silent"), "", empty, 500)
    Int: took = os.time.monotonic_millis() - t0
    match silent
        Ok(r: HttpResponse) =>
            t.assert_true("silent: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("silent: the error says it timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    t.assert_true("silent: returned at the bound (" + (took as String) + " ms)", took >= 450 and took < 2500)

    # A server that keeps sending, too slowly.
    t0 = os.time.monotonic_millis()
    Result(HttpResponse): trickle = net.http.request_with_timeout("GET", url("/trickle"), "", empty, 700)
    took = os.time.monotonic_millis() - t0
    match trickle
        Ok(r: HttpResponse) =>
            t.assert_true("trickle: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("trickle: the error says it timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    t.assert_true("trickle: the bound covers the whole response (" + (took as String) + " ms)", took >= 650 and took < 2500)

    # An HTTPS server that accepts and never answers the handshake.
    t0 = os.time.monotonic_millis()
    Result(HttpResponse): handshake = net.http.request_with_timeout("GET", "https://127.0.0.1:" + ((PORT + 2) as String) + "/", "", empty, 600)
    took = os.time.monotonic_millis() - t0
    match handshake
        Ok(r: HttpResponse) =>
            t.assert_true("handshake: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("handshake: the error says it timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    t.assert_true("handshake: the bound covers the TLS handshake (" + (took as String) + " ms)", took >= 550 and took < 2500)

    # Nothing listening: refused at once, and not reported as a timeout.
    t0 = os.time.monotonic_millis()
    Result(TcpConnection): refused = net.tcp.connect_timeout("127.0.0.1", PORT + 3, 2000)
    took = os.time.monotonic_millis() - t0
    match refused
        Ok(c: TcpConnection) =>
            c.close()
            t.assert_true("refused: must fail", false)
        Err(e: NetError) =>
            t.assert_true("refused: not a timeout (" + e.message + ")", core.strings.starts_with(e.message, "cannot connect"))
    t.assert_true("refused: fails at once (" + (took as String) + " ms)", took < 500)

    # The TLS handshake is part of connecting.
    t0 = os.time.monotonic_millis()
    match net.http.request_with("GET", "https://127.0.0.1:" + ((PORT + 2) as String) + "/", "", empty, HttpOptions(400, 6000, ""))
        Ok(r: HttpResponse) =>
            t.assert_true("connect bound, TLS: must fail", false)
        Err(e: HttpError) =>
            t.assert_true("connect bound, TLS (" + e.message + ")", core.strings.starts_with(e.message, "cannot connect: no HTTPS connection"))
    took = os.time.monotonic_millis() - t0
    t.assert_true("connect bound, TLS: returned at it (" + (took as String) + " ms)", took >= 350 and took < 2500)

    # Once connected it bounds nothing: a slow answer is the request's timeout.
    t0 = os.time.monotonic_millis()
    match net.http.request_with("GET", url("/silent"), "", empty, HttpOptions(200, 700, ""))
        Ok(r: HttpResponse) =>
            t.assert_true("connected: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("connected: the request's timeout (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    took = os.time.monotonic_millis() - t0
    t.assert_true("connected: past the connect bound (" + (took as String) + " ms)", took >= 650 and took < 2500)

    # No bound: request still waits for the complete response.
    match net.http.request("GET", url("/full"), "", empty)
        Ok(r: HttpResponse) =>
            t.assert_eq_string("request: body", core.bytes.to_string(r.body), "full")
        Err(e: HttpError) =>
            t.assert_true("request: unexpected error " + e.message, false)

    return ()
