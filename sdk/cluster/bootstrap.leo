# cluster.bootstrap — the generic, parameterized cluster-node lifecycle
# that `leonardo-c run ... --cluster=enabled ...` activates with ZERO code
# required in the developer's own module (docs/status.md Phase O). Every
# piece here is exactly what tests/demo_two_node_cluster.leo's own run()
# used to hand-wire per-demo (§17 Phases K-N): TLS listen, an optional
# join against a seed node, the §6 gossip ticker, an optional §12
# observability HTTP endpoint, and the mTLS accept loop routing every op
# — including the admin surface (list/shutdown/inspect) — to
# cluster.scheduler's real handlers. Pulled into one reusable module so
# runtime/runner.c can invoke it directly at bootstrap (as a second
# thread, alongside the developer's own `run()`) instead of every
# application hand-copying this wiring.
#
# The accept loop below is NOT infinite the way the demo's own always
# was: it checks cluster.scheduler.should_keep_running() once per
# iteration, so `leonardo-c cluster shutdown` can actually stop it (see
# on_admin_shutdown in cluster.scheduler.leo). This is what lets the
# runtime's process outlive the developer's own `run()` in cluster mode
# without hanging forever with no way to stop it.
#
# Every fn below is `sync`, not the default modifier — same fix as
# cluster.state.leo/observability.leo/gossip.leo/network.leo/scheduler.leo
# (see cluster.state.leo's header for the full incident). configure()
# writes this module's own statics; join_seed()/maybe_join() read/write
# local cluster.state/cluster.network around a legitimate cluster.rpc.join
# RPC call, the same "local state touched around an explicit RPC leg"
# shape already fixed in try_reconnect_seed/push_to_peers/announce_peers.
# run() itself is reached only via runner.c's dlsym'd `cluster.bootstrap.
# __leo_main` symbol (see codegen.rs's find_run_return_type/
# entry_wrapper_ir — the wrapper is emitted by name-matching `fn run()`
# regardless of declared modifier), never through ordinary default-
# modifier call dispatch, so this isn't fixing a reachable bug at THAT
# call boundary specifically — same situation as cluster.scheduler.
# __run_and_push, which is already `public sync fn` for the identical
# reason: `sync` here is still the correct, honest contract for "this
# node's own top-level bootstrap," and keeps the module uniformly
# auditable rather than carving out a silent exception.
module cluster.bootstrap

# net.tcp is never called directly here — it's imported purely so
# `Err(e: NetError) => ...e.message` below resolves: NetError is declared
# in net.tcp, not net.tls, and `load_imports` only registers a type's
# fields for modules THIS module imports directly (non-recursive by
# design — see its own doc comment) — same reason every other module
# matching on NetError (the demo, rpc_smoke_server.leo) imports both.
import net.tls
import net.tcp
import cluster.rpc
import cluster.scheduler
import cluster.gossip
import cluster.state
import cluster.network
import cluster.observability
import io.console
import os.time

# obs_port == 0 means "no observability endpoint" — bind()/serve_background()
# are skipped entirely rather than binding an arbitrary default, since a
# genuinely unwanted extra open port is a worse default than requiring an
# explicit opt-in.
static String: g_node_id = ""
static String: g_cluster_id = ""
static Int: g_core_weight = 1
static Int: g_mem_weight_mb = 1
static String: g_ca_path = ""
static String: g_cert_path = ""
static String: g_key_path = ""
static Int: g_rpc_port = 0
static Int: g_obs_port = 0
# gossip_node_port == 0 means "no seed to join" — this node starts as its
# own cluster-of-one and just waits to be joined by others (the seed-node
# role), matching maybe_join's own gate below.
static String: g_gossip_node_host = ""
static Int: g_gossip_node_port = 0
# Optional SECOND seed (--gossip-node2=host:port): this codebase's
# gossip ticker only refreshes telemetry for peers a node ALREADY
# knows — it never propagates newly-learned peers transitively (a star
# topology's non-seed joiners never learn about each other, confirmed
# directly running 3 nodes). A second explicit seed lets a small
# cluster reach full mesh with a bounded number of join calls (3 for 3
# nodes: B->A, C->A, C->B) instead of needing a real peer-list-gossip
# protocol. port == 0 means "no second seed" (the common case).
static String: g_gossip_node2_host = ""
static Int: g_gossip_node2_port = 0
static Int: g_gossip_interval_ms = 3000
# The address THIS node advertises to peers — in its own join request and
# in the gossip config it hands to whichever seed it dials. Was hardcoded
# to "127.0.0.1" (correct for same-host processes, wrong across
# containers/hosts: a node telling a peer "call me back at 127.0.0.1" is
# telling it to call itself) until --my-host= existed as a CLI flag — same
# bug, same fix already applied to tests/demo_two_node_cluster.leo's own
# MY_HOST env var. Default preserves the old same-host behavior.
static String: g_my_host = "127.0.0.1"
# docs/driver-model.md §3.3: hex SHA256 of this node's loaded
# driver.globalmemory package — runner.c computes this once, from the
# already-verified package manifest, and passes it straight through
# here to cluster.scheduler.configure/cluster.rpc.join.
static String: g_driver_sig = ""
# docs/driver-model.md §3.3a: hex SHA256 aggregate over EVERY module the
# APPLICATION package bundles — same delivery mechanism as g_driver_sig
# above (runner.c computes it once at load time, passes it straight
# through), same join-time-rejection contract, just scoped to the
# developer's own deployed code instead of the driver package.
static String: g_app_sig = ""

public sync fn configure(node_id: String, cluster_id: String, core_weight: Int, mem_weight_mb: Int, ca_path: String, cert_path: String, key_path: String, rpc_port: Int, obs_port: Int, gossip_node_host: String, gossip_node_port: Int, gossip_interval_ms: Int, driver_sig: String, gossip_node2_host: String, gossip_node2_port: Int, my_host: String, app_sig: String) -> ()
    g_node_id = node_id
    g_cluster_id = cluster_id
    g_core_weight = core_weight
    g_mem_weight_mb = mem_weight_mb
    g_ca_path = ca_path
    g_cert_path = cert_path
    g_key_path = key_path
    g_rpc_port = rpc_port
    g_obs_port = obs_port
    g_gossip_node_host = gossip_node_host
    g_gossip_node_port = gossip_node_port
    g_gossip_interval_ms = gossip_interval_ms
    g_driver_sig = driver_sig
    g_gossip_node2_host = gossip_node2_host
    g_gossip_node2_port = gossip_node2_port
    g_my_host = my_host
    g_app_sig = app_sig
    return ()

# Bounded retry (5 attempts, 500ms apart -- up to ~2s of retry spacing,
# plus whatever each attempt itself blocks for) around the single RPC
# leg. Before this existed, a transient failure on the FIRST and ONLY
# attempt permanently stranded the joiner: the raw TCP three-way
# handshake into a seed completes as soon as that seed's listen()
# backlog exists (independent of when the seed's own userspace loop
# actually reaches accept()), so a joiner starting the instant its own
# readiness gate fires can race a seed that is a few hundred
# milliseconds from finishing its own startup steps (maybe_join() on
# the seed's own side, gossip/reannounce ticker spin-up) before
# reaching its accept() loop -- previously this surfaced as
# net.tls.connect's SSL_connect() blocking INDEFINITELY (no timeout
# existed on that fd at all, see tls_ops.c's leo_tls_connect), so the
# join looked hung rather than failed, with no "join failed" line ever
# printed. Fixed at two layers: leo_tls_connect now bounds the
# handshake to 5s instead of blocking forever, and this retry loop
# gives a handful of bounded attempts so that bounded timeout (or a
# fast ECONNREFUSED, if the seed hadn't even called listen() yet) gets
# a second chance instead of being fatal on the first miss. Found via
# runtime/demo_rest_cluster_2node.sh failing ~1-in-20 runs with node-b
# never logging "joined" within a 30s caller-side wait — see
# docs/status.md, "cluster.bootstrap join: bounded handshake timeout +
# retry".
#
# A well-formed REJECTION (p.accepted == false — unknown cluster name,
# driver signature mismatch, docs/driver-model.md §3.3) is deliberately
# NOT retried: that's a real, stable decision from the seed, not a
# transient failure, and retrying it would just spam the seed's log
# for no benefit.
sync fn join_seed(host: String, port: Int) -> ()
    match port == 0
        true => return ()
        false => ()
    Peer: seed = Peer(host: host, port: port)
    Int: attempt = 0
    Int: max_attempts = 5
    loop
        attempt = attempt + 1
        match cluster.rpc.join(seed, g_ca_path, g_cert_path, g_key_path, g_cluster_id, g_node_id, g_my_host, g_rpc_port, g_driver_sig, g_app_sig)
            Err(e: RpcError) =>
                match attempt >= max_attempts
                    true =>
                        io.console.eprintln(g_node_id + ": join failed after " + (attempt as String) + " attempt(s): " + e.message)
                        break
                    false =>
                        os.time.sleep_millis(500)
            Ok(p: PeerExchange) =>
                match p.accepted
                    false =>
                        # A well-formed response the seed nonetheless refused
                        # (unknown cluster name, driver signature mismatch —
                        # docs/driver-model.md §3.3): NOT a successful join.
                        # Registering the seed as a peer here regardless of
                        # `accepted` was a real, pre-existing bug (found while
                        # building §3.3's enforcement) — it made a REJECTED
                        # join look identical to an accepted one from the
                        # joiner's own point of view, defeating any rejection
                        # reason the seed gives.
                        io.console.eprintln(g_node_id + ": join rejected by " + p.node_id + ": " + p.reason)
                        break
                    true =>
                        io.console.eprintln(g_node_id + ": joined " + p.node_id)
                        cluster.state.upsert_peer(p.node_id, host, port, 0, 0)
                        cluster.state.set_peer_ai(p.node_id, p.ai)
                        # Late-join catch-up (Arc B, see docs/status.md): the
                        # seed's whole network resource tree at the moment of
                        # joining, applied exactly like a live wire message —
                        # apply_snapshot is shared with the steady-state
                        # propagation path, so the two can never drift apart.
                        cluster.network.apply_snapshot(ConfigSnapshot.deserialize(p.network_snapshot))
                        break
    return ()

sync fn maybe_join() -> ()
    join_seed(g_gossip_node_host, g_gossip_node_port)
    join_seed(g_gossip_node2_host, g_gossip_node2_port)
    return ()

# The runtime-invoked entry point — `cluster.bootstrap.__leo_main`,
# called by runner.c as a second thread alongside the developer's own
# `run()` when `--cluster=enabled` is passed (see runtime/runner.c and
# docs/status.md Phase O for the packaging mechanism that makes this
# module's own __leo_main exist even when the developer's module never
# imports cluster.bootstrap). Blocks until `leonardo-c cluster shutdown`
# stops the accept loop.
public sync fn run() -> Int
    cluster.scheduler.configure(g_node_id, g_cluster_id, g_core_weight, g_mem_weight_mb, g_ca_path, g_cert_path, g_key_path, g_driver_sig, g_app_sig)
    cluster.gossip.configure(g_node_id, g_core_weight, g_mem_weight_mb, g_ca_path, g_cert_path, g_key_path, g_gossip_interval_ms, g_cluster_id, g_my_host, g_rpc_port, g_gossip_node_host, g_gossip_node_port, g_driver_sig, g_app_sig)

    match g_obs_port == 0
        true => ()
        false =>
            match cluster.observability.bind(g_obs_port)
                Err(e: ObsError) =>
                    io.console.eprintln(g_node_id + ": observability bind failed: " + e.message)
                Ok(v: Bool) =>
                    cluster.observability.serve_background()
                    io.console.eprintln(g_node_id + ": observability listening on 127.0.0.1:" + (g_obs_port as String))

    match net.tls.listen(g_rpc_port, g_ca_path, g_cert_path, g_key_path)
        Err(e: NetError) =>
            io.console.eprintln(g_node_id + ": cluster rpc listen failed: " + e.message)
            return 0 - 1
        Ok(server: TlsListener) =>
            io.console.eprintln(g_node_id + ": cluster rpc listening on 127.0.0.1:" + (g_rpc_port as String))
            maybe_join()
            cluster.gossip.start_ticker()
            cluster.network.start_reannounce_ticker()

            loop
                match cluster.scheduler.should_keep_running()
                    false => break
                    true => ()
                match server.accept()
                    Err(e2: NetError) => ()
                    Ok(conn: TlsConnection) =>
                        match cluster.rpc.handle_one(conn, fn(r: JoinRequest) ->
                            return cluster.scheduler.on_join(r)
                        , fn(r: SlotRequest) ->
                            return cluster.scheduler.on_slot(r)
                        , fn(r: DispatchRequest) ->
                            return cluster.scheduler.on_dispatch(r)
                        , fn(r: HeartbeatRequest) ->
                            return cluster.scheduler.on_heartbeat(r)
                        , fn(r: RevokeRequest) ->
                            return cluster.scheduler.on_revoke(r)
                        , fn(r: LeaveNotice) ->
                            return cluster.scheduler.on_leave(r)
                        , fn(r: PeerSample) ->
                            return cluster.scheduler.on_peer_exchange(r)
                        , fn(r: AsyncDispatch) ->
                            return cluster.scheduler.on_dispatch_async(r)
                        , fn(r: TaskResultNotice) ->
                            return cluster.scheduler.on_task_result(r)
                        , fn(r: AdminListRequest) ->
                            return cluster.scheduler.on_admin_list(r)
                        , fn(r: AdminShutdownRequest) ->
                            return cluster.scheduler.on_admin_shutdown(r)
                        , fn(r: AdminInspectRequest) ->
                            return cluster.scheduler.on_admin_inspect(r)
                        , fn(r: AdminHotDeployRequest) ->
                            return cluster.scheduler.on_admin_hotdeploy(r)
                        , fn(payload: Array(Byte)) ->
                            return cluster.scheduler.on_driver_msg(payload)
                        )
                            Err(e3: RpcError) => ()
                            Ok(handled: Bool) => ()
                        conn.close()
            io.console.eprintln(g_node_id + ": cluster shutting down")
            return 0
