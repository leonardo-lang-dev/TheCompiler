# examples/pwa_live_demo/server.leo — the PWA's own listener: static
# assets (fixture/) plus a same-origin /api/dashboard route combining
# live cluster state (cluster.state, same StatsResponse pattern as
# examples/cluster_dashboard.leo) with the ONE hot-deployable value in
# this whole demo, examples.pwa_live_demo.logic.greeting_message(). Same
# env-var convention as pwa_server.leo/cluster_dashboard.leo
# (SERVE/NODE_LABEL/PORT/*_ROOT — cluster-wide propagation for free, no
# extra wiring needed for a node that joins later to pick up this same
# port/handler).
#
# This is a SEPARATE port from the native REST-callable front door
# (api.leo, driver.rest_gateway's --rest-port) — see api.leo's own
# header comment for why. Run runtime/demo_pwa_live_hotdeploy.sh for the
# full proof: a 2-node cluster, curl both doors, hot-deploy
# examples.pwa_live_demo.logic live, curl both doors again.
#
# Run it single-node:
#   PWA_ROOT=examples/pwa_live_demo/fixture leonardo-c run examples/pwa_live_demo/server.leo
#   open http://127.0.0.1:8080/
#
# Cluster-wide, same convention as pwa_server.leo/cluster_dashboard.leo's
# own header comments:
#   PWA_ROOT=... leonardo-c run examples/pwa_live_demo/server.leo --cluster=enabled \
#       --ca=ca.pem --cert=server.pem --key=server.key \
#       --rpc-port=9000 --node-id=a --port=8080
#   PWA_ROOT=... SERVE=0 leonardo-c run examples/pwa_live_demo/server.leo \
#       --cluster=enabled --ca=ca.pem --cert=client.pem --key=client.key \
#       --rpc-port=9001 --node-id=b --gossip-node=127.0.0.1:9000
module examples.pwa_live_demo.server

import net.tcp
import net.http
import net.http_server
import cluster.state
import cluster.custom_metrics
import examples.pwa_live_demo.logic
import examples.pwa_live_demo.stats
import io.console
import os.process
import os.time

static String: g_node_label = "node"
static Int: g_port = 0
static String: g_root = "./examples/pwa_live_demo/fixture"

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

# ── /api/dashboard — live greeting + cluster stats + request counts,
# one fetch. `greeting` is examples.pwa_live_demo.logic.greeting_
# message() as of THIS request — hot-deploying that module changes what
# shows up here on the very next poll, no reload, no restart.
# greeting_calls/primes_calls/sort_calls come straight from examples.
# pwa_live_demo.stats — the exact same counters GET /metrics/prometheus
# (on --obs-port) reports via cluster.custom_metrics, below.
type DashboardResponse(node_label: String, timestamp_ms: Int, greeting: String, peer_count: Int, token_count: Int, task_count: Int, peers: Array(PeerInfo), tasks: Array(TaskInfo), greeting_calls: Int, primes_calls: Int, sort_calls: Int)

fn dashboard_json() -> String
    return DashboardResponse(
        g_node_label,
        os.time.now_millis(),
        examples.pwa_live_demo.logic.greeting_message(),
        cluster.state.peer_count(),
        cluster.state.token_count(),
        cluster.state.task_count(),
        cluster.state.list_peers(),
        cluster.state.list_tasks(),
        examples.pwa_live_demo.stats.greeting_calls(),
        examples.pwa_live_demo.stats.primes_calls(),
        examples.pwa_live_demo.stats.sort_calls()
    ).serialize_json()

# Feeds examples.pwa_live_demo.stats' three request counters into a real
# Prometheus scrape (GET /metrics/prometheus, cluster.observability,
# already wired automatically by cluster.bootstrap whenever --obs-port=
# is passed — no extra server, no extra port to open here). A thin local
# wrapper rather than passing stats.poll_metrics directly to begin_
# polling: keeps the cross-module function-value boundary at exactly one
# well-understood call site.
sync fn poll_metrics() -> Array(CustomMetric)
    return examples.pwa_live_demo.stats.poll_metrics()

# ── routing + server plumbing ────────────────────────────────────────────
# See examples/cluster_dashboard.leo's own comment on `route()` for why
# "/" -> "/index.html" is handled HERE (serve_static_cached has no such
# convention of its own) and why this module imports net.http directly
# (a real, still-open compiler gap around reconstructing a cross-module
# HttpRequest — see that file's comment for the full story; importing
# net.http directly is the documented workaround).
fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/api/dashboard"
        true => return net.http_server.json_response(200, dashboard_json())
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

# Operator-facing liveness line, same purpose as pwa_server.leo/
# cluster_dashboard.leo's own status_watcher — not part of the
# dashboard's own data path.
stream status_watcher(Int)
    loop
        io.console.eprintln(g_node_label + ": peer_count=" + (cluster.state.peer_count() as String))
        push 1
        os.time.sleep_millis(2000)

public fn run() -> Int
    g_node_label = env_or("NODE_LABEL", "node")
    g_port = env_int("PORT", 8080)
    g_root = env_or("PWA_ROOT", "./examples/pwa_live_demo/fixture")

    start stream status_watcher
    cluster.custom_metrics.begin_polling(poll_metrics, 2000)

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
