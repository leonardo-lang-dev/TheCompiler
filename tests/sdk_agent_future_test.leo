module tests.sdk_agent_future_test

# The `future fn` agent examples of docs/llm-guide.md §11 ("Agents:
# concurrent model calls with `future fn`"), verbatim, run against a fake
# local "model" server that answers each request with "echo:" + its body.
# Keep the two in sync: this file is what proves the guide's code runs.
# Returns 0 when every check holds, or the number of the first failure.

import io.console
import core.bytes
import core.strings
import net.tcp
import net.http
import net.http_server
import os.fs

const Int: PORT = 59153

# ── guide: the shared call ────────────────────────────────────────────

public type LlmError(message: String)

# One bounded model call. `future` lets a caller start several at once.
future fn ask_model(url: String, body: String, timeout_ms: Int) -> Result(String)
    HttpResponse: resp = net.http.request_with_timeout("POST", url, "Content-Type: application/json\r\n", core.bytes.from_string(body), timeout_ms) bail fn(e: HttpError) => LlmError(e.message)
    return when
        resp.status == 200 => Ok(core.bytes.to_string(resp.body))
        _ => Err(LlmError("model answered " + (resp.status as String)))

# `.await()` adds a Result of its own: a `future fn` returning Result(T)
# awaits to Result(Result(T)).
fn text_or(r: Result(Result(String)), fallback: String) -> String
    match r
        Ok(inner) =>
            match inner
                Ok(text) => return text
                Err(e: LlmError) => return fallback
        Err(_) => return fallback

# ── guide example 1: two calls in parallel ────────────────────────────

type Turn(facts: String, reply: String)

fn turn(url: String, extract_body: String, reply_body: String) -> Turn
    # Both calls start here; the turn takes as long as the slower one.
    Promise(Result(String)): facts = ask_model(url, extract_body, 20000)
    Promise(Result(String)): reply = ask_model(url, reply_body, 20000)
    return Turn(text_or(facts.await(), "{}"), text_or(reply.await(), "Scusa, puoi ripetere?"))

# ── guide example 2: a list of calls, at most `batch` in flight ───────

fn ask_all(url: String, bodies: Array(String), batch: Int) -> Array(String)
    Array(String): out = []
    Int: lo = 0
    loop
        match lo >= bodies.len()
            true => break
            false => ()
        Array(Promise(Result(String))): ps = []
        Int: i = lo
        loop
            match i >= bodies.len() or i >= lo + batch
                true => break
                false => ()
            ps.append(ask_model(url, bodies.get(i), 20000))
            i = i + 1
        Int: j = 0
        loop
            match j >= ps.len()
                true => break
                false => ()
            out.append(text_or(ps.get(j).await(), ""))
            j = j + 1
        lo = i
    return out

# ── guide example 3: fire and forget, pinned to this machine ──────────

# A `-> ()` future needs no `.await()`. `local`: the log file is on this
# machine, so the write must happen here.
future local fn log_event(path: String, line: String) -> ()
    match os.fs.open_append(path)
        Ok(f) =>
            f.write_bytes(core.bytes.from_string(line + "\n"))
            f.close()
        Err(_) => ()
    return ()

# ── the fake model server and the checks ──────────────────────────────

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, net.http_server.text_response(200, "echo:" + core.bytes.to_string(req.body)))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn serve(listener: TcpListener, n: Int) -> ()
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

fn check(ok: Bool, code: Int, first: Int) -> Int
    match first != 0
        true => return first
        false => ()
    match ok
        true => return 0
        false => return code

fn run() -> Int
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            io.console.println("listen failed: " + e.message)
            return 99
        Ok(listener) =>
            # 2 calls for turn() + 5 for ask_all().
            Promise(()): server = serve(listener, 7)
            String: url = "http://127.0.0.1:" + (PORT as String) + "/v1/chat"
            Int: f = 0
            Turn: t = turn(url, "{\"q\":\"facts\"}", "{\"q\":\"reply\"}")
            f = check(t.facts == "echo:{\"q\":\"facts\"}", 1, f)
            f = check(t.reply == "echo:{\"q\":\"reply\"}", 2, f)
            Array(String): got = ask_all(url, ["a", "b", "c", "d", "e"], 2)
            f = check(got == ["echo:a", "echo:b", "echo:c", "echo:d", "echo:e"], 3, f)
            server.await()
            # A refused connection comes back as the fallback, not a crash.
            f = check(text_or(ask_model("http://127.0.0.1:1/", "x", 2000).await(), "fallback") == "fallback", 4, f)
            String: path = "/tmp/leo_sdk_agent_future_" + (PORT as String) + ".log"
            log_event(path, "turn done")
            io.console.println("agent future examples: " + (f as String))
            return f
