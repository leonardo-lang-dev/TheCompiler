# examples/http2_server.leo — a small HTTP/2 API server, over either
# plain h2c (cleartext prior-knowledge — what curl --http2-prior-
# knowledge and net.http2's own tests speak, no certs needed) or real
# TLS+ALPN if CERT_PATH/KEY_PATH are set (what an actual browser or
# `curl --http2` needs — see net.tls.listen_alpn).
#
# Run it over h2c (no certs needed):
#   leonardo-c run examples/http2_server.leo
#   curl --http2-prior-knowledge http://127.0.0.1:8080/
#   curl --http2-prior-knowledge -X POST -d 'hi' http://127.0.0.1:8080/echo
#
# Run it over TLS+ALPN:
#   CERT_PATH=server.pem KEY_PATH=server.key PORT=8443 leonardo-c run examples/http2_server.leo
#   curl --http2 --cacert server.pem https://127.0.0.1:8443/
module examples.http2_server

import net.tcp
import net.tls
import net.http2
import net.http
import core.bytes
import io.console
import os.process

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

fn env_int(name: String, fallback: Int) -> Int
    match os.process.env(name)
        None => return fallback
        Some(v: String) =>
            match v as Int
                Ok(n: Int) => return n
                Err(bad: String) => return fallback

fn route(req: Http2Request) -> Http2Response
    match req.path == "/echo"
        true =>
            return Http2Response(200, [HttpHeader("content-type", "text/plain")], req.body, [])
        false =>
            match req.path == "/"
                true =>
                    String: body = "hello from Leonardo over " + req.scheme + " HTTP/2 (" + req.method + " " + req.path + ")"
                    return Http2Response(200, [HttpHeader("content-type", "text/plain")], core.bytes.from_string(body), [])
                false =>
                    Array(Byte): empty_body = []
                    return Http2Response(404, [], empty_body, [])

future fn handle_tcp(conn: TcpConnection) -> ()
    Result(()): r = net.http2.serve_tcp(conn, route)
    match r
        Ok(_) => ()
        Err(e: Http2ConnError) => io.console.eprintln("connection error: " + e.message)
    conn.close()
    return ()

future fn accept_loop_tcp(listener: TcpListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_tcp(conn)
            Err(_) => ()
        i = i + 1
    return ()

future fn handle_tls(conn: TlsConnection) -> ()
    match conn.alpn_protocol() == "h2"
        true =>
            Result(()): r = net.http2.serve_tls(conn, route)
            match r
                Ok(_) => ()
                Err(e: Http2ConnError) => io.console.eprintln("connection error: " + e.message)
        false =>
            io.console.eprintln("client did not negotiate h2 (got '" + conn.alpn_protocol() + "') — closing")
    conn.close()
    return ()

future fn accept_loop_tls(listener: TlsListener, n: Int) -> ()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        match listener.accept()
            Ok(conn) =>
                Promise(()): handled = handle_tls(conn)
            Err(_) => ()
        i = i + 1
    return ()

sync fn run() -> Int
    Int: max_conns = env_int("MAX_CONNS", 50)
    String: cert = env_or("CERT_PATH", "")
    String: key = env_or("KEY_PATH", "")

    match cert == "" or key == ""
        true =>
            Int: port = env_int("PORT", 8080)
            match net.tcp.listen(port)
                Err(e: NetError) =>
                    io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
                    return 1
                Ok(listener: TcpListener) =>
                    io.console.println("h2c (cleartext, prior-knowledge) listening on 0.0.0.0:" + (port as String))
                    Promise(()): server = accept_loop_tcp(listener, max_conns)
                    Result(()): server_result = server.await()
                    listener.close()
                    return 0
        false =>
            Int: tls_port = env_int("PORT", 8443)
            match net.tls.listen_alpn(tls_port, cert, key, ["h2", "http/1.1"])
                Err(e2: NetError) =>
                    io.console.eprintln("listen_alpn(" + (tls_port as String) + ") failed: " + e2.message)
                    return 1
                Ok(tls_listener: TlsListener) =>
                    io.console.println("HTTP/2 over TLS+ALPN listening on 0.0.0.0:" + (tls_port as String))
                    Promise(()): tls_server = accept_loop_tls(tls_listener, max_conns)
                    Result(()): tls_server_result = tls_server.await()
                    tls_listener.close()
                    return 0
