# examples/webserver.leo — a cluster-wide HTTP server.
#
# Run it single-node:
#   leonardo-c run examples/webserver.leo
#   curl http://127.0.0.1:8080/
#
# Run it as a real cluster (Arc B, docs/status.md): the ONLY thing this
# file does to become cluster-wide is call `net.tcp.listen(port).
# serve(accept_loop)` — a plain, non-cluster-aware call. `--cluster=
# enabled` (which needs zero code here; see cluster.bootstrap.leo/
# tests/cluster_cli_node.leo) does the rest: every node that joins the
# cluster binds and serves THIS SAME port automatically, via the reverse
# symtable lookup that recovers `accept_loop`'s qualified name and
# propagates it through the cluster-wide network resource tree. Two
# terminals:
#
#   # node A (seed):
#   leonardo-c run examples/webserver.leo --cluster=enabled \
#       --ca=ca.pem --cert=server.pem --key=server.key \
#       --rpc-port=9000 --node-id=a --node-label=a \
#       --port=8080
#
#   # node B (joins A) — binds its OWN copy of :8080 automatically:
#   leonardo-c run examples/webserver.leo --cluster=enabled \
#       --ca=ca.pem --cert=client.pem --key=client.key \
#       --rpc-port=9001 --node-id=b --node-label=b \
#       --gossip-node=127.0.0.1:9000 --port=8080
#
#   curl http://127.0.0.1:8080/        # hits node A directly
#   curl http://127.0.0.1:8080/        # (from node B's host) hits node B
#                                       # — same route, same port, two
#                                       #   independent processes, neither
#                                       #   one wrote any join/gossip code.
#
# `--node-label`/`--port` are plain Leonardo env vars (PORT/NODE_LABEL,
# read below) — distinct from `--node-id`/`--rpc-port`/etc, which are
# runner.c's own cluster-bootstrap flags, consumed before this module's
# `run()` ever executes. `runtime/gen_test_certs.sh <dir>` generates a
# throwaway ca/server/client cert set for local experiments.
module examples.webserver

import net.tcp
import net.http_server
import cluster.state
import cluster.network
import runtime.core.ffi.NetTopo as NetTopo
import core.strings
import core.bytes
import io.console
import os.process
import os.time

static String: g_node_label = "node"
static Int: g_port = 0

# Proves Arc B propagation happened on THIS node, independent of whether
# this node could actually bind `g_port` itself — on a single machine two
# processes can never both hold the same literal port, but the cluster-
# wide CONFIGURATION (this scan) still arrives on every member, exactly
# as it would on separate hosts where the bind would also succeed. Mirrors
# tests/cluster_network_demo.leo's own find_port_entry.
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
                        match NetTopo.leo_nettopo_get_handler_qualified_name(h) == "examples.webserver.accept_loop"
                            true => return true
                            false => ()
        i = i + 1
    return false

# Background, visible-in-the-terminal proof of propagation — prints once
# a second for the whole life of the process, so `--cluster=enabled`
# users can literally watch a joining node pick up the port without
# needing to curl it (impossible on one machine anyway, once another
# node already holds it).
stream status_watcher(Int)
    loop
        Int: peers = cluster.state.peer_count()
        Bool: registered = cluster_port_registered()
        io.console.eprintln(g_node_label + ": peer_count=" + (peers as String) + " cluster_port_registered=" + bool_str(registered))
        push 1
        os.time.sleep_millis(1000)

fn bool_str(b: Bool) -> String
    match b
        true => return "true"
        false => return "false"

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

fn info_json() -> String
    Int: peers = cluster.state.peer_count()
    return "{\"node_label\":\"" + g_node_label + "\",\"peer_count\":" + (peers as String) + "}"

fn route(req: HttpRequest) -> HttpResponse
    match req.path == "/"
        true =>
            return net.http_server.text_response(200, "Leonardo cluster webserver — served by node '" + g_node_label + "'\n")
        false =>
            match req.path == "/health"
                true =>
                    return net.http_server.text_response(200, "OK\n")
                false =>
                    match req.path == "/info"
                        true =>
                            return net.http_server.json_response(200, info_json())
                        false =>
                            match core.strings.starts_with(req.path, "/echo/")
                                true =>
                                    String: name = req.path.substring(6, req.path.len())
                                    return net.http_server.text_response(200, "echo from '" + g_node_label + "': " + name + "\n")
                                false =>
                                    return net.http_server.not_found()

# One connection: parse the request, route it, write the response.
# `future fn` call sites only resolve same-module (net.http_server's own
# doc comment) — this IS the boilerplate that comment says every
# application writes itself.
future fn handle_one(conn: TcpConnection) -> ()
    match net.http_server.read_request(conn)
        Ok(req: HttpRequest) =>
            net.http_server.write_response(conn, route(req))
        Err(e: HttpServerError) =>
            conn.close()
    return ()

# Genuinely captureless, public, top-level — the one shape the Arc B
# reverse-lookup Integration point can resolve to a qualified name and
# ship to every other cluster node (docs/status.md). Never called
# directly by this module; `listener.serve(accept_loop)` below hands it
# to the driver's accept reactor, which pushes each accepted connection's
# raw handle into `conns`.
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

    start stream status_watcher

    # SERVE=0 lets a joining node prove it NEVER calls listen()/serve()
    # itself — the whole point of Arc B. On separate hosts this node
    # would still end up genuinely bound and serving on `g_port`, purely
    # via the cluster-wide propagation reverse-lookup (docs/status.md);
    # on one shared machine the bind would conflict with whichever node
    # got there first, which is exactly why `status_watcher` above checks
    # NetTopo directly instead of relying on a second successful bind.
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
                            io.console.println(g_node_label + ": listening on 0.0.0.0:" + (g_port as String))

    # serve() is asynchronous (registers with the accept reactor and
    # returns immediately) — without --cluster=enabled there is nothing
    # else keeping this process alive, so run() itself blocks forever
    # here. Under --cluster=enabled the cluster-bootstrap thread already
    # blocks the process regardless (see cluster.bootstrap.run()'s own
    # accept loop) — this loop is harmless there too, just redundant.
    loop
        os.time.sleep_millis(1000)
    return 0
