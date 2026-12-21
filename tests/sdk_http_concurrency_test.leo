module tests.sdk_http_concurrency_test

# More concurrent net.http requests than the scheduler has workers, against
# a local net.http_server. Client fetches and server handlers all block in
# real syscalls (connect/accept/recv), so this needs the future-fn pool to
# grow past the core count; on a 4-core machine 8 fetches + 8 handlers +
# the accept loop is 17 blocking tasks. The Promises are kept in an
# Array(Promise) and awaited in a loop.
#
# Regression for docs/status.md "Not reproducible: the net.http
# 'sibling-bail deadlock'": an August build hung on 4 concurrent fetches
# written this way, and sdk_http_server_test.leo capped itself at 3 for
# that reason. Returns 0 when every request got a 200, 1 otherwise.

import io.console
import net.tcp
import net.http
import net.http_server

const Int: PORT = 59151
const Int: N = 8

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, net.http_server.text_response(200, "ok"))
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

future fn fetch(url: String) -> Result(HttpResponse)
    return net.http.request_with_timeout("GET", url, "", [], 20000)

fn status_of(r: Result(Result(HttpResponse))) -> Int
    match r
        Ok(inner) =>
            match inner
                Ok(resp: HttpResponse) => return resp.status
                Err(e: HttpError) => return 0
        Err(_) => return 0

sync fn run() -> Int
    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            io.console.println("listen failed: " + e.message)
            return 1
        Ok(listener) =>
            Promise(()): server = accept_loop(listener, N)
            String: url = "http://127.0.0.1:" + (PORT as String) + "/"
            Array(Promise(Result(HttpResponse))): ps = []
            Int: i = 0
            loop
                match i >= N
                    true => break
                    false => ()
                ps.append(fetch(url))
                i = i + 1
            Int: ok = 0
            Int: j = 0
            loop
                match j >= N
                    true => break
                    false => ()
                match status_of(ps.get(j).await()) == 200
                    true =>
                        ok = ok + 1
                    false => ()
                j = j + 1
            server.await()
            io.console.println("net.http concurrency: " + (ok as String) + "/" + (N as String) + " requests answered 200")
            match ok == N
                true => return 0
                false => return 1
