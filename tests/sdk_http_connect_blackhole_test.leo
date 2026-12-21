# sdk_http_connect_blackhole_test — net.tcp.connect_timeout and
# net.http.request_with_timeout against a host that never answers the SYN
# (team report C1; moved here from sdk_http_timeout_test, whose other cases
# run on Windows too, 0.7 plan W5).
#
# The unreachable host is simulated with a Linux kernel behaviour: a
# listener with a full backlog drops new SYNs, so a connect waits instead
# of being refused. A Python script fills a backlog of 0 with non-blocking
# connects, which the SDK has no way to make. Windows answers a full
# backlog with a reset instead, so this test is Linux-only by nature
# (tests/windows/run_programs.sh lists it as a known difference). It also
# holds PORT + 2, as before, though only PORT + 1 is used here. The
# connect bound's own checks against it (HttpOptions, from 0.6.1) are here
# for the same reason.
module tests.sdk_http_connect_blackhole_test

import net.http
import net.tcp
import os.fs
import os.shell
import os.time
import core.bytes
import core.strings
import core.testing

const Int: PORT = 59853

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    String: dir = "/tmp/leonardo_http_connect_blackhole_test"
    os.shell.run("mkdir -p " + dir)
    os.shell.run("pkill -f '[l]eonardo_http_connect_blackhole_test/' ; sleep 0.2")
    String: hold = (
        "import socket, time\n" +
        "full = socket.socket(socket.AF_INET, socket.SOCK_STREAM)\n" +
        "full.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)\n" +
        "full.bind(('127.0.0.1', " + ((PORT + 1) as String) + "))\n" +
        "full.listen(0)\n" +
        "fillers = []\n" +
        "for _ in range(8):\n" +
        "    c = socket.socket(socket.AF_INET, socket.SOCK_STREAM)\n" +
        "    c.setblocking(False)\n" +
        "    c.connect_ex(('127.0.0.1', " + ((PORT + 1) as String) + "))\n" +
        "    fillers.append(c)\n" +
        "mute = socket.socket(socket.AF_INET, socket.SOCK_STREAM)\n" +
        "mute.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)\n" +
        "mute.bind(('127.0.0.1', " + ((PORT + 2) as String) + "))\n" +
        "mute.listen(8)\n" +
        "mute.settimeout(10)\n" +
        "open('" + dir + "/ready', 'w').close()\n" +
        "held = []\n" +
        "try:\n" +
        "    while True:\n" +
        "        held.append(mute.accept()[0])\n" +
        "except OSError:\n" +
        "    pass\n"
    )
    match os.fs.open_write(dir + "/hold.py")
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string(hold))
            f.close()
        Err(e: IOError) =>
            t.assert_true("wrote hold.py", false)
    # Waits for the helper to say both sockets listen: a fixed 400 ms was
    # shorter than a cold Python start on a machine just booted, and every
    # check then saw a refused connect instead of a silent one.
    os.fs.delete(dir + "/ready")
    os.shell.run("python3 " + dir + "/hold.py > /dev/null 2>&1 &")
    Int: waited = 0
    loop
        match os.fs.exists(dir + "/ready") or waited >= 10000
            true => break
            false => ()
        os.time.sleep_millis(50)
        waited = waited + 50
    t.assert_true("the helper listens", os.fs.exists(dir + "/ready"))
    Array(Byte): empty = []
    Int: t0 = 0
    Int: took = 0

    # Connecting to a host that never answers the SYN.
    t0 = os.time.monotonic_millis()
    Result(TcpConnection): blackhole = net.tcp.connect_timeout("127.0.0.1", PORT + 1, 400)
    took = os.time.monotonic_millis() - t0
    match blackhole
        Ok(c: TcpConnection) =>
            c.close()
            t.assert_true("connect_timeout: must time out", false)
        Err(e: NetError) =>
            t.assert_true("connect_timeout: says it timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    t.assert_true("connect_timeout: returned at the bound (" + (took as String) + " ms)", took >= 350 and took < 2500)

    t0 = os.time.monotonic_millis()
    Result(HttpResponse): unreachable = net.http.request_with_timeout("GET", "http://127.0.0.1:" + ((PORT + 1) as String) + "/", "", empty, 500)
    took = os.time.monotonic_millis() - t0
    match unreachable
        Ok(r: HttpResponse) =>
            t.assert_true("unreachable: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("unreachable: the error says it timed out (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    t.assert_true("unreachable: the bound covers connecting (" + (took as String) + " ms)", took >= 450 and took < 2500)

    # A bound on connecting alone, shorter than the request's: the same
    # unreachable host fails at it, as a connection that can't be made.
    t0 = os.time.monotonic_millis()
    Result(HttpResponse): gone = net.http.request_with("GET", "http://127.0.0.1:" + ((PORT + 1) as String) + "/", "", empty, HttpOptions(400, 6000, ""))
    took = os.time.monotonic_millis() - t0
    match gone
        Ok(r: HttpResponse) =>
            t.assert_true("connect bound: must fail", false)
        Err(e: HttpError) =>
            t.assert_eq_string("connect bound: a connection that can't be made", e.message, "cannot connect: no connection to '127.0.0.1:" + ((PORT + 1) as String) + "' within 400 ms")
    t.assert_true("connect bound: returned at it (" + (took as String) + " ms)", took >= 350 and took < 2500)

    # Also without a bound on the whole request.
    t0 = os.time.monotonic_millis()
    match net.http.request_with("GET", "http://127.0.0.1:" + ((PORT + 1) as String) + "/", "", empty, HttpOptions(400, 0, ""))
        Ok(r: HttpResponse) =>
            t.assert_true("connect bound alone: must fail", false)
        Err(e: HttpError) =>
            t.assert_true("connect bound alone (" + e.message + ")", core.strings.starts_with(e.message, "cannot connect"))
    took = os.time.monotonic_millis() - t0
    t.assert_true("connect bound alone: returned at it (" + (took as String) + " ms)", took >= 350 and took < 2500)

    # The request's own bound wins when it passes first, and is a timeout.
    t0 = os.time.monotonic_millis()
    match net.http.request_with("GET", "http://127.0.0.1:" + ((PORT + 1) as String) + "/", "", empty, HttpOptions(5000, 400, ""))
        Ok(r: HttpResponse) =>
            t.assert_true("shorter request bound: must time out", false)
        Err(e: HttpError) =>
            t.assert_true("shorter request bound: a timeout (" + e.message + ")", core.strings.starts_with(e.message, "timed out"))
    took = os.time.monotonic_millis() - t0
    t.assert_true("shorter request bound: returned at it (" + (took as String) + " ms)", took >= 350 and took < 2500)

    # The same for a streamed response.
    t0 = os.time.monotonic_millis()
    match net.http.open_stream_with("GET", "http://127.0.0.1:" + ((PORT + 1) as String) + "/", "", empty, HttpOptions(400, 6000, ""))
        Ok(s: HttpStream) =>
            s.close()
            t.assert_true("connect bound, stream: must fail", false)
        Err(e: HttpError) =>
            t.assert_true("connect bound, stream (" + e.message + ")", core.strings.starts_with(e.message, "cannot connect"))
    took = os.time.monotonic_millis() - t0
    t.assert_true("connect bound, stream: returned at it (" + (took as String) + " ms)", took >= 350 and took < 2500)

    t.print_summary("net.tcp.connect_timeout / request_with_timeout against an unreachable host")
    return t.failed
