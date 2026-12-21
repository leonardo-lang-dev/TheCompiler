# sdk_http_stream_test — net.http's streaming responses (open_stream,
# HttpStream): a body read a line, an event or a piece at a time as it
# arrives, docs/ai-http-driver-design.md HD-8.
#
# A raw-socket server written in Leonardo (net.tcp, in a `future fn` beside
# the client; it was a Python script started through a POSIX shell, which
# kept the test from running on Windows) answers each path with one shape of response,
# sent in small pieces with pauses, so that a line, an event, a chunk-size
# line or a CRLF is cut across reads:
#   /chunked    chunked, with a chunk extension and a trailer, then held
#               open: the reads end at the terminal chunk, not at a close;
#   /length     Content-Length, then held open;
#   /close      neither: the body ends when the server closes;
#   /sse        a text/event-stream (comments, multi-line data, event and
#               id, CRLF lines, an event with no data, one cut by the end);
#   /binary     256 bytes, every value, in several chunks (read_some);
#   /slow       a pause between two lines longer than a read's timeout;
#   /endless    events until the client closes: the server sees the close
#               (how a model server is told to stop generating), and
#               /endless-stopped then answers how many it sent;
#   /truncated  Content-Length 100, 5 bytes, then a close;
#   /bad-chunk  a chunk size that isn't hex;
#   /silent     no answer at all: open_stream's own timeout;
#   /notfound   a 404 with a body, read like any other;
#   HEAD        no body, whatever Content-Length says.
module tests.sdk_http_stream_test

import net.http
import net.tcp
import os.time
import core.bytes
import core.strings
import core.testing

const Int: PORT = 31843

fn url(path: String) -> String
    return "http://127.0.0.1:" + (PORT as String) + path

# --- the server -----------------------------------------------------------

sync fn b(s: String) -> Array(Byte)
    return core.bytes.from_string(s)

sync fn head(status: String, hdrs: Array(String)) -> Array(Byte)
    String: out = "HTTP/1.1 " + status + "\r\n"
    Int: i = 0
    loop
        match i >= hdrs.len()
            true => break
            false => ()
        out = out + hdrs.get(i) + "\r\n"
        i = i + 1
    return b(out + "\r\n")

sync fn hex(n: Int) -> String
    String: digits = "0123456789abcdef"
    match n < 16
        true => return digits.substring(n, n + 1)
        false => return hex(n / 16) + digits.substring(n % 16, n % 16 + 1)

sync fn chunk_ext(data: Array(Byte), ext: String) -> Array(Byte)
    return b(hex(data.len()) + ext + "\r\n").concat(data).concat(b("\r\n"))

sync fn chunk(data: Array(Byte)) -> Array(Byte)
    return chunk_ext(data, "")

# data[from, to), to clipped to the end.
sync fn part(data: Array(Byte), from: Int, to: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = from
    loop
        match i >= to or i >= data.len()
            true => break
            false => ()
        out.append(data.get(i))
        i = i + 1
    return out

# `data` split into chunks of `size` bytes each, then the terminal chunk.
sync fn chunked(data: Array(Byte), size: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= data.len()
            true => break
            false => ()
        out = out.concat(chunk(part(data, i, i + size)))
        i = i + size
    return out.concat(b("0\r\n\r\n"))

# Sent `step` bytes at a time with a pause, so a line, an event, a
# chunk-size line or a CRLF is cut across the client's reads.
fn trickle(conn: TcpConnection, data: Array(Byte), step: Int) -> ()
    Int: i = 0
    loop
        match i >= data.len()
            true => break
            false => ()
        conn.send_bytes(part(data, i, i + step))
        os.time.sleep_millis(20)
        i = i + step
    return ()

# Waits until the client hangs up (recv returns nothing).
fn until_closed(conn: TcpConnection) -> ()
    loop
        match conn.recv_bytes(4096).len() == 0
            true => break
            false => ()
    return ()

# The request line's first two words: the method and the path.
fn request_line(conn: TcpConnection) -> Array(String)
    String: req = ""
    loop
        match core.strings.contains(req, "\r\n\r\n")
            true => break
            false => ()
        Array(Byte): got = conn.recv_bytes(65536)
        match got.len() == 0
            true => return []
            false => ()
        req = req + core.bytes.to_string(got)
    Array(String): words = core.strings.split(core.strings.split(req, "\r\n").get(0), " ")
    match words.len() >= 2
        true => return [words.get(0), words.get(1)]
        false => return []

# Answers one request. Returns how many events /endless sent before the
# client closed (-1 for the other paths), which the next request,
# /endless-stopped, reads back.
fn answer(conn: TcpConnection, method: String, path: String, endless_sent: Int) -> Int
    String: lf = "\n"
    match method == "HEAD"
        true =>
            conn.send_bytes(head("200 OK", ["Content-Length: 8"]))
            until_closed(conn)
            return -1
        false => ()
    match path
        "/chunked" =>
            conn.send_bytes(head("200 OK", ["Transfer-Encoding: chunked"]))
            Array(Byte): body = chunk(b("alp")).concat(chunk_ext(b("ha" + lf + "be"), ";ext=1")).concat(chunk(b("ta\r\n"))).concat(chunk(b("gamma")))
            trickle(conn, body.concat(b("0\r\nX-Trailer: 1\r\n\r\n")), 3)
            until_closed(conn)
        "/length" =>
            String: body = "one" + lf + "two" + lf
            conn.send_bytes(head("200 OK", ["Content-Length: " + (body.len() as String)]))
            trickle(conn, b(body), 5)
            until_closed(conn)
        "/close" =>
            conn.send_bytes(head("200 OK", []))
            trickle(conn, b("x1" + lf + "x2"), 2)
        "/sse" =>
            conn.send_bytes(head("200 OK", ["Content-Type: text/event-stream", "Transfer-Encoding: chunked"]))
            String: ev = ": a comment" + lf + "event: token" + lf + "id: 7" + lf + "data: hel" + lf + "data: lo" + lf + lf
            ev = ev + "data:no-space\r\n\r\n"
            ev = ev + "retry: 10" + lf + lf
            ev = ev + "data: last" + lf + lf
            ev = ev + "data: dangling" + lf
            trickle(conn, chunked(b(ev), 7), 5)
        "/binary" =>
            conn.send_bytes(head("200 OK", ["Transfer-Encoding: chunked"]))
            Array(Byte): data = []
            Int: i = 0
            loop
                match i >= 256
                    true => break
                    false => ()
                data.append(i as Byte)
                i = i + 1
            trickle(conn, chunked(data, 40), 64)
        "/slow" =>
            conn.send_bytes(head("200 OK", ["Transfer-Encoding: chunked"]).concat(chunk(b("first" + lf))))
            os.time.sleep_millis(1500)
            conn.send_bytes(chunk(b("second" + lf)).concat(b("0\r\n\r\n")))
        "/endless" =>
            conn.send_bytes(head("200 OK", ["Content-Type: text/event-stream", "Transfer-Encoding: chunked"]))
            Int: n = 0
            loop
                match n >= 1500
                    true => return 0
                    false => ()
                match conn.send_bytes(chunk(b("data: " + (n as String) + lf + lf))) < 1
                    true => return n
                    false => ()
                n = n + 1
                os.time.sleep_millis(20)
        "/endless-stopped" =>
            String: body = endless_sent as String
            conn.send_bytes(head("200 OK", ["Content-Length: " + (body.len() as String)]).concat(b(body)))
            until_closed(conn)
        "/truncated" =>
            conn.send_bytes(head("200 OK", ["Content-Length: 100"]).concat(b("short")))
        "/bad-chunk" =>
            conn.send_bytes(head("200 OK", ["Transfer-Encoding: chunked"]).concat(b("zz\r\ndata\r\n")))
            until_closed(conn)
        "/silent" =>
            until_closed(conn)
        "/notfound" =>
            conn.send_bytes(head("404 Not Found", ["Content-Length: 4"]).concat(b("nope")))
            until_closed(conn)
        _ => ()
    return -1

# The client's requests come one at a time, so the server takes them one
# at a time, until /stop.
future fn serve(listener: TcpListener) -> Int
    Int: served = 0
    Int: endless_sent = -1
    loop
        match listener.accept()
            Ok(conn: TcpConnection) =>
                Array(String): rl = request_line(conn)
                match rl.len() == 2 and rl.get(1) == "/stop"
                    true =>
                        conn.close()
                        return served
                    false => ()
                match rl.len() == 2
                    true =>
                        Int: sent = answer(conn, rl.get(0), rl.get(1), endless_sent)
                        match sent >= 0
                            true =>
                                endless_sent = sent
                            false => ()
                    false => ()
                conn.close()
                served = served + 1
            Err(e: NetError) =>
                return served

# --- the client -----------------------------------------------------------

# Every line of the body, then whether it ended (None) rather than failed.
fn all_lines(s: HttpStream, timeout_ms: Int) -> Array(String)
    Array(String): out = []
    loop
        match s.read_line(timeout_ms)
            Ok(next: Option(String)) =>
                match next
                    Some(line: String) =>
                        out.append(line)
                    None =>
                        out.append("<end>")
                        break
            Err(e: HttpError) =>
                out.append("<error: " + e.message + ">")
                break
    return out

fn lines_case(t: TestReport, path: String, expected: String)
    Int: t0 = os.time.monotonic_millis()
    match net.http.open_stream("GET", url(path), "", [], 5000)
        Ok(s: HttpStream) =>
            t.assert_eq_int(path + ": status", s.status(), 200)
            String: got = core.strings.join(all_lines(s, 5000), "|")
            Int: elapsed = os.time.monotonic_millis() - t0
            s.close()
            t.assert_eq_string(path + ": lines", got, expected)
            t.assert_true(path + ": ended without waiting for the server to close (" + (elapsed as String) + " ms)", elapsed < 2000)
        Err(e: HttpError) =>
            t.assert_true(path + ": open_stream failed: " + e.message, false)
    return ()

fn sse_case(t: TestReport)
    match net.http.open_stream("GET", url("/sse"), "Accept: text/event-stream\r\n", [], 5000)
        Ok(s: HttpStream) =>
            match s.header("content-type")
                Some(v: String) =>
                    t.assert_eq_string("/sse: header lookup ignores case", v, "text/event-stream")
                None =>
                    t.assert_true("/sse: Content-Type header present", false)
            Array(String): got = []
            loop
                match s.read_event(5000)
                    Ok(next: Option(SseEvent)) =>
                        match next
                            Some(ev: SseEvent) =>
                                got.append(ev.event + "/" + ev.data + "/" + ev.id)
                            None =>
                                got.append("<end>")
                                break
                    Err(e: HttpError) =>
                        got.append("<error: " + e.message + ">")
                        break
            s.close()
            t.assert_eq_string("/sse: events", core.strings.join(got, "|"), "token/hel\nlo/7|/no-space/|/last/|<end>")
        Err(e: HttpError) =>
            t.assert_true("/sse: open_stream failed: " + e.message, false)
    return ()

fn binary_case(t: TestReport)
    match net.http.open_stream("GET", url("/binary"), "", [], 5000)
        Ok(s: HttpStream) =>
            Array(Byte): all = []
            Int: pieces = 0
            Bool: failed = false
            loop
                match s.read_some(5000)
                    Ok(next: Option(Array(Byte))) =>
                        match next
                            Some(b: Array(Byte)) =>
                                all = all.concat(b)
                                pieces = pieces + 1
                            None => break
                    Err(e: HttpError) =>
                        t.assert_true("/binary: read_some failed: " + e.message, false)
                        failed = true
                        break
            s.close()
            t.assert_eq_int("/binary: 256 bytes", all.len(), 256)
            Bool: same = all.len() == 256
            Int: i = 0
            loop
                match i >= all.len()
                    true => break
                    false => ()
                match (all.get(i) as Int) == i
                    true => ()
                    false =>
                        same = false
                        break
                i = i + 1
            t.assert_true("/binary: every byte value, in order", same)
            t.assert_true("/binary: more than one piece (" + (pieces as String) + ")", pieces > 1)
        Err(e: HttpError) =>
            t.assert_true("/binary: open_stream failed: " + e.message, false)
    return ()

fn slow_case(t: TestReport)
    match net.http.open_stream("GET", url("/slow"), "", [], 5000)
        Ok(s: HttpStream) =>
            match s.read_line(5000)
                Ok(next: Option(String)) =>
                    t.assert_true("/slow: first line", next == Some("first"))
                Err(e: HttpError) =>
                    t.assert_true("/slow: first line: " + e.message, false)
            Int: t0 = os.time.monotonic_millis()
            match s.read_line(300)
                Ok(next: Option(String)) =>
                    t.assert_true("/slow: a read waiting past its timeout fails", false)
                Err(e: HttpError) =>
                    Int: waited = os.time.monotonic_millis() - t0
                    t.assert_true("/slow: timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
                    t.assert_true("/slow: after about its timeout (" + (waited as String) + " ms)", waited >= 250 and waited < 1200)
            String: rest = core.strings.join(all_lines(s, 5000), "|")
            t.assert_eq_string("/slow: the stream goes on after a timed-out read", rest, "second|<end>")
            s.close()
        Err(e: HttpError) =>
            t.assert_true("/slow: open_stream failed: " + e.message, false)
    return ()

fn endless_case(t: TestReport)
    match net.http.open_stream("GET", url("/endless"), "", [], 5000)
        Ok(s: HttpStream) =>
            Int: n = 0
            loop
                match n >= 3
                    true => break
                    false => ()
                match s.read_event(5000)
                    Ok(next: Option(SseEvent)) =>
                        match next
                            Some(ev: SseEvent) =>
                                t.assert_eq_string("/endless: event " + (n as String), ev.data, n as String)
                            None =>
                                t.assert_true("/endless: ended early", false)
                                break
                    Err(e: HttpError) =>
                        t.assert_true("/endless: " + e.message, false)
                        break
                n = n + 1
            s.close()
            s.close()
            match s.read_line(1000)
                Ok(next: Option(String)) =>
                    t.assert_true("/endless: a read after close returns None", next == None)
                Err(e: HttpError) =>
                    t.assert_true("/endless: a read after close: " + e.message, false)
            # The server answers the next request once it has seen the close.
            match net.http.request_with_timeout("GET", url("/endless-stopped"), "", [], 5000)
                Ok(r: HttpResponse) =>
                    String: stopped = core.bytes.to_string(r.body)
                    t.assert_true("/endless: the server saw the close and stopped (after " + stopped + " events)", stopped != "0" and stopped != "-1" and stopped != "")
                Err(e: HttpError) =>
                    t.assert_true("/endless: the server saw the close: " + e.message, false)
        Err(e: HttpError) =>
            t.assert_true("/endless: open_stream failed: " + e.message, false)
    return ()

# A read that must fail, and the t0 of its message.
fn failing_case(t: TestReport, path: String, expected: String)
    match net.http.open_stream("GET", url(path), "", [], 5000)
        Ok(s: HttpStream) =>
            match s.read_rest(5000)
                Ok(b: Array(Byte)) =>
                    t.assert_true(path + ": read_rest should fail, got " + (b.len() as String) + " bytes", false)
                Err(e: HttpError) =>
                    t.assert_true(path + ": fails with '" + e.message + "'", core.strings.contains(e.message, expected))
            s.close()
        Err(e: HttpError) =>
            t.assert_true(path + ": open_stream failed: " + e.message, false)
    return ()

fn silent_case(t: TestReport)
    Int: t0 = os.time.monotonic_millis()
    match net.http.open_stream("GET", url("/silent"), "", [], 500)
        Ok(s: HttpStream) =>
            t.assert_true("/silent: open_stream should time out", false)
            s.close()
        Err(e: HttpError) =>
            Int: waited = os.time.monotonic_millis() - t0
            t.assert_true("/silent: timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
            t.assert_true("/silent: after about its timeout (" + (waited as String) + " ms)", waited < 1500)
    return ()

fn notfound_case(t: TestReport)
    match net.http.open_stream("GET", url("/notfound"), "", [], 5000)
        Ok(s: HttpStream) =>
            t.assert_eq_int("/notfound: status", s.status(), 404)
            match s.read_rest(5000)
                Ok(b: Array(Byte)) =>
                    t.assert_eq_string("/notfound: body", core.bytes.to_string(b), "nope")
                Err(e: HttpError) =>
                    t.assert_true("/notfound: " + e.message, false)
            s.close()
        Err(e: HttpError) =>
            t.assert_true("/notfound: open_stream failed: " + e.message, false)
    return ()

fn head_case(t: TestReport)
    Int: t0 = os.time.monotonic_millis()
    match net.http.open_stream("HEAD", url("/length"), "", [], 5000)
        Ok(s: HttpStream) =>
            match s.read_line(5000)
                Ok(next: Option(String)) =>
                    t.assert_true("HEAD: no body", next == None)
                Err(e: HttpError) =>
                    t.assert_true("HEAD: " + e.message, false)
            s.close()
            t.assert_true("HEAD: without waiting for a body", os.time.monotonic_millis() - t0 < 2000)
        Err(e: HttpError) =>
            t.assert_true("HEAD: open_stream failed: " + e.message, false)
    return ()

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("the server listens on " + (PORT as String) + ": " + e.message, false)
        Ok(listener: TcpListener) =>
            Promise(Int): server = serve(listener)
            lines_case(t, "/chunked", "alpha|beta|gamma|<end>")
            lines_case(t, "/length", "one|two|<end>")
            lines_case(t, "/close", "x1|x2|<end>")
            sse_case(t)
            binary_case(t)
            slow_case(t)
            endless_case(t)
            failing_case(t, "/truncated", "closed before the end")
            failing_case(t, "/bad-chunk", "bad chunk size")
            silent_case(t)
            notfound_case(t)
            head_case(t)
            match net.http.request_with_timeout("GET", url("/stop"), "", [], 5000)
                Ok(r: HttpResponse) => t.assert_true("/stop: the server closes without answering", false)
                Err(e: HttpError) => ()
            match server.await()
                Ok(n: Int) => t.assert_eq_int("the server answered every request", n, 13)
                Err(e: String) => t.assert_true("the server finished: " + e, false)
            listener.close()
    t.print_summary("net.http streaming responses (open_stream)")
    return t.failed
