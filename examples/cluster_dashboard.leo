# examples/cluster_dashboard.leo — a real, installable PWA showing this
# Leonardo cluster's own live state.
#
# Two things riding on one HTTP server, same shape as examples/pwa_server.leo
# (SERVE/NODE_LABEL/PORT env-var convention, future fn accept_loop/handle_one,
# net.tcp.listen(port).serve(accept_loop), cluster-wide propagation — any
# node that joins picks up this same port/handler automatically, no extra
# wiring needed):
#
#   - Static PWA assets (manifest.json, sw.js, index.html, styles.css,
#     app.js, icon.svg — examples/cluster_dashboard_fixture/) served via
#     net.http_server.serve_static_cached + maybe_gzip, exactly like
#     pwa_server.leo. A real manifest + service worker, not a smoke-test
#     stub: installable, works offline showing last-known state.
#   - A live JSON API, GET /api/stats, built via the compiler's
#     declarative JSON codec (StatsResponse(...).serialize_json() — see
#     docs/status.md, "JSON codec") rather than reusing
#     cluster.observability.leo's own /metrics, /peers, /tasks routes:
#     its own JSON builders are private to it, and one `type` declaration
#     here is cheaper and safer than widening cluster.observability's
#     public surface just for this example. Everything it reports
#     (peer_count/token_count/task_count, the full peer/task lists)
#     already exists in cluster.state — this file adds no new
#     cluster-state tracking of its own.
#
# The demo that actually matters: run this on one node with SERVE=1, then
# a second with SERVE=0 pointed at the first via --gossip-node — the
# dashboard's peer table fills in live as the second node's gossip
# handshake completes, no page reload, no dashboard-specific propagation
# code. That's cluster.network's existing propagation story, made visible.
#
# Run it single-node:
#   leonardo-c run examples/cluster_dashboard.leo
#   open http://127.0.0.1:8080/
#
# Cluster-wide, same convention as webserver.leo/pwa_server.leo's own
# header comments:
#   leonardo-c run examples/cluster_dashboard.leo --cluster=enabled \
#       --ca=ca.pem --cert=server.pem --key=server.key \
#       --rpc-port=9000 --node-id=a --port=8080
#   NODE_LABEL=node-b SERVE=0 leonardo-c run examples/cluster_dashboard.leo \
#       --cluster=enabled --ca=ca.pem --cert=client.pem --key=client.key \
#       --rpc-port=9001 --node-id=b --gossip-node=127.0.0.1:9000 --port=8080
module examples.cluster_dashboard

import net.tcp
import net.http
import net.http_server
import cluster.state
import io.console
import os.process
import os.time

static String: g_node_label = "node"
static Int: g_port = 0
static String: g_root = "./examples/cluster_dashboard_fixture"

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

# ── /api/stats — the live cluster-state JSON the frontend polls ─────────
# Decoded/encoded via the compiler's declarative JSON codec (docs/
# status.md, "JSON codec") — `StatsResponse`'s field names/order match
# `PeerInfo`/`TaskInfo` (cluster.state.leo) exactly, so the wire shape is
# unchanged from the hand-rolled version this replaces.

type StatsResponse(node_label: String, timestamp_ms: Int, peer_count: Int, token_count: Int, task_count: Int, peers: Array(PeerInfo), tasks: Array(TaskInfo))

fn stats_json() -> String
    return StatsResponse(
        g_node_label,
        os.time.now_millis(),
        cluster.state.peer_count(),
        cluster.state.token_count(),
        cluster.state.task_count(),
        cluster.state.list_peers(),
        cluster.state.list_tasks()
    ).serialize_json()

# ── routing + server plumbing ────────────────────────────────────────────

# serve_static/serve_static_cached serve the literal request path under
# root_dir with no "/" -> "/index.html" convention of their own (root_dir
# + "/" is a directory, not a file, so it 404s) -- every other example in
# this repo happens to never request bare "/", so this gap was never hit
# before. Rewritten here rather than in the SDK: this "what's the site's
# own root document" mapping is a caller policy, not a static-file-serving
# primitive's job.
#
# Reconstructing an HttpRequest here (below) is why this module imports
# net.http directly, not just net.http_server: docs/status.md documents a
# real, previously-unhit compiler gap ("A transitively-imported type's
# fields never get registered for a THIRD module that only imports the
# middle one") -- HttpRequest is declared in net.http_server, but its own
# `headers: Array(HttpHeader)` field's element type, HttpHeader, is owned
# by net.http. Constructing a fresh HttpRequest from a module that only
# imports net.http_server (never net.http itself) hits exactly that gap
# and produces invalid LLVM IR ("use of undefined value
# '%arrclone.exit.N'") instead of a clean compile error -- confirmed by
# this file being the first real code in the repo to actually construct a
# cross-module HttpRequest this way. Importing net.http directly is the
# documented workaround, not a fix -- the underlying gap in
# `gen_constructor_call`/`type_fields` collection is still open.
fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/api/stats"
        true => return net.http_server.json_response(200, stats_json())
        false =>
            HttpRequest: effective = req
            match req.path == "/"
                true =>
                    effective = HttpRequest(req.method, "/index.html", req.query, req.version, req.headers, req.body)
                false => ()
            HttpResponse: resp = net.http_server.serve_static_cached(g_root, effective, 3600)
            return net.http_server.maybe_gzip(effective, resp)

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

# Operator-facing liveness line, same purpose as pwa_server.leo's own
# status_watcher — not part of the dashboard's own data path.
stream status_watcher(Int)
    loop
        io.console.eprintln(g_node_label + ": peer_count=" + (cluster.state.peer_count() as String))
        push 1
        os.time.sleep_millis(2000)

public fn run() -> Int
    g_node_label = env_or("NODE_LABEL", "node")
    g_port = env_int("PORT", 8080)
    g_root = env_or("DASHBOARD_ROOT", "./examples/cluster_dashboard_fixture")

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
