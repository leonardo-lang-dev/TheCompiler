# examples/pwa_server.leo — cluster-wide static PWA server.
#
# Same shape as examples/webserver.leo (SERVE/NODE_LABEL/PORT env-var
# convention, `future fn accept_loop`/`handle_one`, `net.tcp.listen(port).
# serve(accept_loop)`) — Arc B's cluster-wide propagation (docs/status.md)
# needs nothing extra here either: any node that joins picks up this same
# port/handler automatically. What's new versus webserver.leo is the
# ROUTE itself: instead of hand-built text/JSON responses, every request
# falls through to `net.http_server.serve_static_cached` (ETag/
# If-None-Match/Cache-Control, docs/status.md's "PWA support" writeup)
# wrapped in `maybe_gzip` (Accept-Encoding: gzip, real RFC 1952 framing) —
# this file is genuinely just routing + policy, all the actual static-
# file/caching/compression logic lives in the SDK.
#
# PWA_ROOT (env var, default "./examples/pwa_fixture") is the directory
# served — runtime/demo_pwa_smoke.sh builds a small throwaway fixture
# there (index.html, manifest.webmanifest, sw.js, one sizable .js asset)
# before starting this process.
#
# Run it single-node:
#   PWA_ROOT=/path/to/fixture leonardo-c run examples/pwa_server.leo
#   curl http://127.0.0.1:8080/index.html
#
# Cluster-wide, same convention as webserver.leo's own header comment:
#   PWA_ROOT=... leonardo-c run examples/pwa_server.leo --cluster=enabled \
#       --ca=ca.pem --cert=server.pem --key=server.key \
#       --rpc-port=9000 --node-id=a --port=8080
#   PWA_ROOT=... SERVE=0 leonardo-c run examples/pwa_server.leo \
#       --cluster=enabled --ca=ca.pem --cert=client.pem --key=client.key \
#       --rpc-port=9001 --node-id=b --gossip-node=127.0.0.1:9000 --port=8080
module examples.pwa_server

import net.tcp
import net.http_server
import cluster.state
import cluster.network
import runtime.core.ffi.NetTopo as NetTopo
import io.console
import os.process
import os.time

static String: g_node_label = "node"
static Int: g_port = 0
static String: g_root = "./examples/pwa_fixture"

# Same propagation proof as examples/webserver.leo's own
# cluster_port_registered — see that file's comment for the full
# rationale (a single machine can never have two processes bind the same
# literal port, so this checks the cluster-wide CONFIGURATION arrived,
# independent of whether THIS node could also bind it).
fn cluster_port_registered() -> Bool
    String: port_str = g_port as String
    Int: n = NetTopo.leo_nettopo_list_all_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: h = NetTopo.leo_nettopo_list_all_hash_at(i)
        match NetTopo.leo_nettopo_get_kind(h) == cluster.network.KIND_PORT
            false => ()
            true =>
                match NetTopo.leo_nettopo_get_data(h) == port_str
                    false => ()
                    true =>
                        match NetTopo.leo_nettopo_get_handler_qualified_name(h) == "examples.pwa_server.accept_loop"
                            true => return true
                            false => ()
        i = i + 1
    return false

fn bool_str(b: Bool) -> String
    match b
        true => return "true"
        false => return "false"

stream status_watcher(Int)
    loop
        Int: peers = cluster.state.peer_count()
        Bool: registered = cluster_port_registered()
        io.console.eprintln(g_node_label + ": peer_count=" + (peers as String) + " cluster_port_registered=" + bool_str(registered))
        push 1
        os.time.sleep_millis(1000)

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
    HttpResponse: resp = net.http_server.serve_static_cached(g_root, req, 3600)
    return net.http_server.maybe_gzip(req, resp)

future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

public fn accept_loop(conns: Stream(Int)) -> ()
    Cursor(Int): cur = conns.subscribe()
    loop
        match cur.read()
            Some(h: Int) =>
                Promise(()): handled = handle_one(net.tcp.wrap_connection_handle(h))
            None => break
    return ()

public fn run() -> Int
    g_node_label = env_or("NODE_LABEL", "node")
    g_port = env_int("PORT", 8080)
    g_root = env_or("PWA_ROOT", "./examples/pwa_fixture")

    start stream status_watcher

    match env_or("SERVE", "1") == "0"
        true =>
            io.console.println(g_node_label + ": SERVE=0 — never calling listen()/serve() itself; watching for the port to arrive via cluster propagation instead")
        false =>
            match net.tcp.listen(g_port)
                Err(e: NetError) =>
                    io.console.eprintln(g_node_label + ": listen(" + (g_port as String) + ") failed: " + e.message)
                    return 1
                Ok(listener) =>
                    match listener.serve(accept_loop)
                        Err(e2: NetError) =>
                            io.console.eprintln(g_node_label + ": serve() failed: " + e2.message)
                            return 1
                        Ok(_) =>
                            io.console.println(g_node_label + ": listening on 0.0.0.0:" + (g_port as String) + " serving " + g_root)

    loop
        os.time.sleep_millis(1000)
    return 0
