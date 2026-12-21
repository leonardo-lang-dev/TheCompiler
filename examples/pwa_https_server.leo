# examples/pwa_https_server.leo — single-node HTTPS static PWA server.
#
# Companion to examples/pwa_server.leo (plain HTTP, cluster-wide) — HTTPS
# has no driver.network/Arc-B wiring today (docs/status.md: TLS listener
# acceptance exists at the C layer, but the driver-contract wiring for it
# is deliberately deferred, a pre-existing gap outside this pass's scope),
# so this is single-node only: `net.tls.listen` + `TlsListener.accept()`'s
# own accept-loop (the same idiom tests/sdk_https_server_test.leo already
# proves), routing through net.https_server.read_request_tls and (structural
# interface conformance, docs/leonardo-spec.md) the SAME
# net.http_server.write_response net.tcp's plain version already uses. The ROUTE itself
# is identical in spirit to pwa_server.leo's: serve_static_cached wrapped
# in maybe_gzip, all real logic living in the SDK.
#
# Run it:
#   PWA_ROOT=/path/to/fixture leonardo-c run examples/pwa_https_server.leo \
#       --  # CA_PATH/CERT_PATH/KEY_PATH/PORT env vars, see below
#   curl --cacert ca.pem https://127.0.0.1:8443/index.html
module examples.pwa_https_server

import net.tcp
import net.tls
import net.https_server
import net.http_server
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

fn route(req: HttpRequest) -> HttpResponse
    HttpResponse: resp = net.http_server.serve_static_cached(env_or("PWA_ROOT", "./examples/pwa_fixture"), req, 3600)
    return net.http_server.maybe_gzip(req, resp)

future fn handle_one(conn: TlsConnection) -> ()
    match net.https_server.read_request_tls(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

future fn accept_loop(listener: TlsListener, n: Int) -> ()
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

sync fn run() -> Int
    Int: port = env_int("PORT", 8443)
    String: ca = env_or("CA_PATH", "ca.pem")
    String: cert = env_or("CERT_PATH", "server.pem")
    String: key = env_or("KEY_PATH", "server.key")
    Int: max_conns = env_int("MAX_CONNS", 50)

    match net.tls.listen(port, ca, cert, key)
        Err(e: NetError) =>
            io.console.eprintln("listen(" + (port as String) + ") failed: " + e.message)
            return 1
        Ok(listener) =>
            io.console.println("https listening on 0.0.0.0:" + (port as String) + " serving " + env_or("PWA_ROOT", "./examples/pwa_fixture"))
            Promise(()): server = accept_loop(listener, max_conns)
            Result(()): server_result = server.await()
            listener.close()
            return 0
