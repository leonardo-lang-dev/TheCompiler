# sdk_http_smuggling_test.leo — proves net.http_server's three request-
# smuggling guards (docs/status.md's "HTTP/1.1 security review" writeup)
# actually reject the malicious wire bytes they were added for, not just
# that the ordinary happy path still works. Sends genuinely hand-crafted,
# protocol-ambiguous raw requests over real TCP connections against the
# production net.http_server.read_request/write_response path — not a
# synthetic unit test of the validator functions in isolation, since the
# actual vulnerability is about what read_request does with real bytes
# off the wire.
#
# Rejection is observed as the connection closing without ever writing a
# response: read_request's Err path only ever conn.close()s (matching
# every OTHER malformed-request case this module already had, e.g.
# "malformed request line") — this module was never going to grow a new
# "write a 400 response" behavior just for these three cases alone.
module tests.sdk_http_smuggling_test

import net.tcp
import net.http_server
import core.bytes
import core.testing

const Int: PORT = 59181

fn route(req: HttpRequest) -> HttpResponse
    return net.http_server.text_response(200, "ok")

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(_) =>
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

# Sends `raw` on a fresh connection, then tries to read a response.
# Returns true if the server rejected the request (connection closed with
# zero bytes back), false if it got an actual response (not rejected).
fn probe_rejected(raw: Array(Byte)) -> Bool
    match net.tcp.connect("127.0.0.1", PORT)
        Err(_) => return false
        Ok(conn: TcpConnection) =>
            conn.send_bytes(raw)
            Array(Byte): resp = conn.recv_bytes(4096)
            conn.close()
            return resp.len() == 0

future fn probe_check(raw: Array(Byte)) -> Bool
    return probe_rejected(raw)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen succeeded", false)
        Ok(listener: TcpListener) =>
            Promise(()): server = accept_loop(listener, 4)

            # Control: a genuinely well-formed request must NOT be
            # rejected — the fix must not break ordinary requests.
            Array(Byte): good = core.bytes.from_string("GET / HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
            Promise(Bool): p0 = probe_check(good)
            Result(Bool): outer0 = p0.await()
            match outer0
                Err(_) => t.assert_true("well-formed request probe await did not error", false)
                Ok(rejected0: Bool) => t.assert_true("well-formed GET / is NOT rejected", not rejected0)

            # Finding A: Content-Length + Transfer-Encoding: chunked
            # together (RFC 9112 §6.3, the classic CL.TE/TE.CL primitive).
            Array(Byte): cl_te = core.bytes.from_string("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n0\r\n\r\n")
            Promise(Bool): p1 = probe_check(cl_te)
            Result(Bool): outer1 = p1.await()
            match outer1
                Err(_) => t.assert_true("CL+TE probe await did not error", false)
                Ok(rejected1: Bool) => t.assert_true("request with both Content-Length and Transfer-Encoding: chunked is rejected", rejected1)

            # Finding B: duplicate Content-Length headers with differing
            # values (the CL.CL primitive).
            Array(Byte): dup_cl = core.bytes.from_string("POST /echo HTTP/1.1\r\nHost: x\r\nContent-Length: 5\r\nContent-Length: 999\r\nConnection: close\r\n\r\nhello")
            Promise(Bool): p2 = probe_check(dup_cl)
            Result(Bool): outer2 = p2.await()
            match outer2
                Err(_) => t.assert_true("duplicate Content-Length probe await did not error", false)
                Ok(rejected2: Bool) => t.assert_true("request with duplicate, differing Content-Length headers is rejected", rejected2)

            # Finding C: Transfer-Encoding present but "chunked" is not
            # the final encoding (RFC 9112 §7.3.3).
            Array(Byte): te_not_last = core.bytes.from_string("POST /echo HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked, identity\r\nConnection: close\r\n\r\n0\r\n\r\n")
            Promise(Bool): p3 = probe_check(te_not_last)
            Result(Bool): outer3 = p3.await()
            match outer3
                Err(_) => t.assert_true("TE-not-last probe await did not error", false)
                Ok(rejected3: Bool) => t.assert_true("request whose 'chunked' Transfer-Encoding token is not last is rejected", rejected3)

            Result(()): server_result = server.await()
            listener.close()

    t.print_summary("net.http_server request-smuggling guards (RFC 9112 §6.3/§7.3.3)")
    return t.failed
