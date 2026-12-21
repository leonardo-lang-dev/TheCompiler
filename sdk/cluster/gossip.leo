# cluster.gossip — §6 gossip/telemetry protocol
# (docs/distributed-scheduler-architecture.md §6): periodically refreshes
# RTT/capacity for peers already known via `join` (on_join upserts a new
# peer with rtt_ms=0/capacity=0 — placeholder values, never refreshed
# until now), so §10's choose_placement has real numbers to route on.
#
# Deliberately pure Leonardo on top of cluster.rpc/net.tls, not
# runtime/network.c (confirmed dead — a disconnected uint32_t-node-id
# stub, never wired to anything, using an addressing model incompatible
# with the string-node_id/TLS-Peer(host,port) model every other cluster.*
# module already uses). Matches the exact same pure-Leonardo pattern
# cluster.rpc/cluster.state/cluster.scheduler already established.
#
# Every function here is `sync` — see sdk/cluster/state.leo's header
# comment for the full incident. `gossip_with`/`announce_peers` both make
# a legitimate explicit outbound RPC call, but both also read this node's
# OWN `cluster.state`/statics FIRST — their own invocation still needs to
# stay put, same as `cluster.network.push_to_peers`.
#
# Scope: this refreshes RTT/capacity telemetry for peers already
# discovered via join (do_round/gossip_with/on_peer_exchange below), AND
# propagates knowledge of OTHER peers across the mesh (announce_peers/
# on_peer_announce below, over the generic OP_DRIVER_MSG channel — same
# push-on-change shape cluster.network already uses for port config).
# The two used to be one module's telemetry-only job with propagation
# explicitly out of scope; closed after a real 4-node test showed two
# nodes that never dial each other directly (each only given
# --gossip-node/--gossip-node2 pointing at two OTHER, already-connected
# nodes) never learn about each other otherwise — see docs/driver-model.md
# §4.1. `Array(CustomType)` as a wire payload (PeerAnnounce below) is
# proven safe by cluster.network's own ConfigSnapshot and the admin CLI's
# AdminListResponse, both already shipped.
#
# `leo_cursor_read` (runtime/memory_stream.c) itself is a raw memcpy of
# the ring slot's bytes with no ownership adoption — read in isolation,
# that looked like a real use-after-free risk for a pointer-typed stream
# element (String/Array(T)/a type/interface), and this module used to
# say so here, restricting the ticker below to plain Int for exactly
# that reason. Confirmed otherwise: the COMPILER wraps every `.read()`
# call in `alloc_tagged` (compiler/src/codegen.rs), which tries
# `leo_box_adopt_payload` to cheaply steal the pointer if it's
# frame-owned somewhere — never true for a value fresh out of a stream
# slot — and on that failure falls back to a genuine deep clone
# (`emit_deep_clone_ptr`) for any type where `field_ty_clone_supported`
# is true (String/Array/HashMap/Int, and any type/interface composed
# entirely of those). So `.read()` already produces an independent copy
# for pointer-typed elements today, not an alias — proven both by
# reading that codegen path directly and empirically by
# `tests/sdk_stream_pointer_clone_test.leo` (pushes far past the ring's
# capacity while a cursor holds an early read, under
# `LEO_POISON_FREE=1`). The ticker below still only pushes a plain Int
# because RTT/capacity telemetry has no need for anything richer, not
# because a pointer-typed push would be unsafe — the richer
# Array(GossipRound) result is returned by the synchronous
# run_one_round() instead, which crosses no thread boundary regardless.
module cluster.gossip

import runtime.core.ffi.Capacity as Capacity
import cluster.state
import cluster.rpc
import net.tls
import cluster.network
import cluster.protocol
import os.time
import io.console

public type GossipRound(peer_id: String, rtt_ms: Int, capacity: Int, ok: Bool)

# PeerAnnounce/PeerDescriptor: defined in cluster.rpc, not here — see that
# type's own doc comment for why (a first attempt defining them locally,
# wrapping cluster.state.PeerInfo directly, reproducibly hung on send).

static String: g_node_id = ""
static Int: g_core_weight = 1
static Int: g_mem_weight_mb = 1
static String: g_ca_path = ""
static String: g_cert_path = ""
static String: g_key_path = ""
static Int: g_interval_ms = 2000

# Seed backoff-retry config (Arc B5, see docs/status.md): everything
# join_seed itself needs, mirrored here so the ticker can re-attempt the
# SAME join on its own, on a timer, without cluster.bootstrap's
# involvement. seed_port == 0 means "no seed configured" — this node
# either is the seed itself or was never given one, and the retry below
# is then permanently a no-op, matching bootstrap.maybe_join's own gate.
static String: g_cluster_name = ""
static String: g_my_host      = ""
static Int:    g_my_port      = 0
static String: g_seed_host    = ""
static Int:    g_seed_port    = 0
static String: g_driver_sig   = ""
static String: g_app_sig      = ""

# Capped exponential backoff, doubling from g_interval_ms each failed
# attempt, reset to g_interval_ms on any success — same "cache, not
# source of truth" spirit as gossip_with's own peer eviction: a lost
# seed is retried, never assumed gone for good, but also never hammered.
static Int: g_reconnect_backoff_ms = 2000
static Int: g_next_reconnect_at_ms = 0
const Int: RECONNECT_BACKOFF_CAP_MS = 30000

# TLS paths are static config here (not threaded as explicit params the
# way cluster.rpc's own operations do) for a structural reason, not a
# style choice: `stream ticker` below has no parameter-passing mechanism
# at all (a stream's declared "params" are its element-type annotation,
# not real call args) so its body can only ever read config from
# statics. Keeping run_one_round()'s signature consistent with it (no
# explicit TLS params either) avoids two different calling conventions
# for the same underlying logic.
public sync fn configure(node_id: String, core_weight: Int, mem_weight_mb: Int, ca_path: String, cert_path: String, key_path: String, interval_ms: Int, cluster_name: String, my_host: String, my_port: Int, seed_host: String, seed_port: Int, driver_sig: String, app_sig: String) -> ()
    g_node_id = node_id
    g_core_weight = core_weight
    g_mem_weight_mb = mem_weight_mb
    g_ca_path = ca_path
    g_cert_path = cert_path
    g_key_path = key_path
    g_interval_ms = interval_ms
    g_cluster_name = cluster_name
    g_my_host = my_host
    g_my_port = my_port
    g_seed_host = seed_host
    g_seed_port = seed_port
    g_driver_sig = driver_sig
    g_app_sig = app_sig
    g_reconnect_backoff_ms = interval_ms
    g_next_reconnect_at_ms = 0
    return ()

# This node's own current available-capacity signal — the exact same
# call gossip_with() below already makes to tell PEERS how loaded this
# node is, just exposed here so something local (driver.metrics.render(),
# docs/driver-model.md §8) can read it too instead of only ever leaving
# via a gossip round trip. Before configure() runs, g_core_weight/
# g_mem_weight_mb still hold their static-initializer defaults (1, 1) —
# harmless, matches gossip_with()'s own no-special-casing behavior.
#
# `sync`, not the default modifier — Capacity.leo_capacity_available_
# slots is already `extern sync` (guaranteed local), but a thin default-
# modifier wrapper around it is NOT itself guaranteed local: the
# scheduler could dispatch THIS call to a different cluster node, which
# would answer with THAT node's own capacity instead of the caller's —
# exactly the bug docs/status.md documents for cluster.state.leo's own
# public API, found via this same driver.metrics.render() call chain.
public sync fn my_available_capacity() -> Int
    return Capacity.leo_capacity_available_slots(g_core_weight, g_mem_weight_mb)

# Re-attempts joining the configured seed — the exact same steps
# cluster.bootstrap.join_seed takes (upsert the peer, apply the late-join
# network snapshot), just callable from this ticker on a timer instead of
# once at startup. Only ever invoked when cluster.state.peer_count() == 0
# and a seed is configured (this fn's own caller gates that), so this
# never fires while already-connected.
sync fn try_reconnect_seed() -> ()
    Int: now = os.time.monotonic_millis()
    match now < g_next_reconnect_at_ms
        true => return ()
        false => ()
    Peer: seed = Peer(host: g_seed_host, port: g_seed_port)
    match cluster.rpc.join(seed, g_ca_path, g_cert_path, g_key_path, g_cluster_name, g_node_id, g_my_host, g_my_port, g_driver_sig, g_app_sig)
        Err(e: RpcError) =>
            g_reconnect_backoff_ms = g_reconnect_backoff_ms * 2
            match g_reconnect_backoff_ms > RECONNECT_BACKOFF_CAP_MS
                true =>
                    g_reconnect_backoff_ms = RECONNECT_BACKOFF_CAP_MS
                false => ()
            g_next_reconnect_at_ms = now + g_reconnect_backoff_ms
        Ok(p: PeerExchange) =>
            match p.accepted
                false =>
                    io.console.eprintln(g_node_id + ": reconnect to seed rejected: " + p.reason)
                    g_reconnect_backoff_ms = g_reconnect_backoff_ms * 2
                    match g_reconnect_backoff_ms > RECONNECT_BACKOFF_CAP_MS
                        true =>
                            g_reconnect_backoff_ms = RECONNECT_BACKOFF_CAP_MS
                        false => ()
                    g_next_reconnect_at_ms = now + g_reconnect_backoff_ms
                true =>
                    io.console.eprintln(g_node_id + ": reconnected to " + p.node_id)
                    cluster.state.upsert_peer(p.node_id, g_seed_host, g_seed_port, 0, 0)
                    cluster.state.set_peer_ai(p.node_id, p.ai)
                    cluster.network.apply_snapshot(ConfigSnapshot.deserialize(p.network_snapshot))
                    g_reconnect_backoff_ms = g_interval_ms
                    g_next_reconnect_at_ms = 0
    return ()

# One pairwise round: send our own self-sample, receive theirs, measure
# RTT from OUR side (the only side that can — see
# cluster.scheduler.on_peer_exchange's own comment), refresh the ledger.
#
# Peer departure (docs/driver-model.md §4.1's "cache, not source of
# truth" tradeoff extended to membership itself). A round that fails
# tells one of two things, and gossip treats them apart:
#
#   - the peer refused or failed the connection (connection refused: the
#     process exited or crashed; reset; TLS rejected): it is gone, and it
#     is evicted from the ledger at once. A departed node's data is
#     simply gone in this codebase (no migration), so one such round is
#     enough, and it keeps routing (owner_of's candidate set, §4.1) from
#     aiming at a dead node until the next round;
#   - the round timed out (connect, handshake or answer past the TLS
#     handshake bound, LEO_TLS_HANDSHAKE_MS): the peer may be alive and
#     busy. It is evicted only after GOSSIP_SLOW_ROUNDS such rounds in a
#     row; any answered round ends the run (cluster.state.slow_round,
#     answered).
#
# One timeout used to evict too. On a loaded machine that dropped a live
# AI node seconds after it joined: one handshake missed the 5 s bound,
# and the next agent call found no AI node and raised
# LLMNodeNotAvailable (the 0.7 nightly sweep, docs/status.md). A host
# that is really gone, its packets dropped, is still evicted, after
# GOSSIP_SLOW_ROUNDS rounds instead of one.
#
# A node that comes back (or a fresh node reusing the same id) rejoins
# via a normal `join` call, same as any new peer — eviction here does not
# need to be undone by this module.
#
# Same-machine failover (docs/status.md): this eviction is also the
# "detected via gossip" trigger for cluster.network's own
# retry_unbound_local_ports — a departed peer may have been the one
# actually holding a port on shared hardware, so cluster.network.
# on_peer_departed gets an immediate chance to take over, rather than
# waiting for its own 60s reannounce tick to get around to it.
const Int: GOSSIP_SLOW_ROUNDS = 3

sync fn gossip_with(p: PeerInfo) -> GossipRound
    Peer: target = Peer(host: p.host, port: p.port)
    Int: my_cap = Capacity.leo_capacity_available_slots(g_core_weight, g_mem_weight_mb)
    PeerSample: mine = PeerSample(node_id: g_node_id, host: "", port: 0, capacity: my_cap, ai: cluster.state.self_ai())
    Int: t0 = os.time.monotonic_millis()
    PeerReply: reply = cluster.rpc.exchange_peers_within(target, g_ca_path, g_cert_path, g_key_path, mine, net.tls.handshake_ms())
    match reply.ok
        false =>
            Bool: gone = true
            match reply.slow
                true =>
                    Int: slow = cluster.state.slow_round(p.node_id)
                    gone = slow >= GOSSIP_SLOW_ROUNDS
                    match gone
                        true => io.console.eprintln(g_node_id + ": evicting " + p.node_id + ": " + (slow as String) + " gossip rounds in a row timed out (" + reply.message + ")")
                        false => io.console.eprintln(g_node_id + ": gossip round with " + p.node_id + " timed out (" + (slow as String) + " of " + (GOSSIP_SLOW_ROUNDS as String) + " before eviction): " + reply.message)
                false => ()
            match gone
                true =>
                    cluster.state.remove_peer(p.node_id)
                    cluster.network.on_peer_departed(p.node_id)
                false => ()
            return GossipRound(peer_id: p.node_id, rtt_ms: 0, capacity: 0, ok: false)
        true =>
            PeerSample: theirs = reply.sample
            Int: rtt = os.time.monotonic_millis() - t0
            Bool: again = cluster.state.answered(p.node_id)
            cluster.state.upsert_peer(p.node_id, p.host, p.port, rtt, theirs.capacity)
            cluster.state.set_peer_ai(p.node_id, theirs.ai)
            return GossipRound(peer_id: p.node_id, rtt_ms: rtt, capacity: theirs.capacity, ok: true)

sync fn do_round() -> Array(GossipRound)
    Array(GossipRound): out = []
    Array(PeerInfo): peers = cluster.state.list_peers()
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        out.append(gossip_with(peers.get(i)))
        i = i + 1
    return out

# Synchronous, direct entry point — one full round against every
# currently-known peer, returned immediately. No thread, no stream
# involved; used both by tests (deterministic) and by anything that wants
# an on-demand refresh instead of waiting for the background ticker.
public sync fn run_one_round() -> Array(GossipRound)
    return do_round()

# Cluster-wide peer-topology propagation (DRIVER_MSG_ROUTE_PEER_GOSSIP) —
# same push_to_peers shape cluster.network already uses for port config:
# broadcast the current full peer list to every peer THIS node knows.
# Ignoring RpcError here is deliberate, not silent failure: an
# unreachable peer is gossip's own concern (do_round/gossip_with already
# evicts it on its own next round), this is just one more best-effort
# fan-out on top of an already-established connection pattern.
sync fn announce_peers() -> ()
    Array(PeerInfo): peers = cluster.state.list_peers()
    Array(PeerDescriptor): descriptors = []
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        descriptors.append(PeerDescriptor(node_id: p.node_id, host: p.host, port: p.port, capacity: p.capacity))
        i = i + 1
    PeerAnnounce: announce = PeerAnnounce(peers: descriptors)
    Array(Byte): payload = announce.serialize()
    Int: j = 0
    Int: m = peers.len()
    loop
        match j >= m
            true => break
            false => ()
        PeerInfo: p2 = peers.get(j)
        Peer: target = Peer(host: p2.host, port: p2.port)
        match cluster.rpc.driver_msg(target, g_ca_path, g_cert_path, g_key_path, cluster.protocol.DRIVER_MSG_ROUTE_PEER_GOSSIP, payload)
            Err(e: RpcError) => ()
            Ok(_) => ()
        j = j + 1
    return ()

# Server side, routed here by cluster.scheduler.on_driver_msg. Empty-ack
# return matches cluster.network.on_wire_message's own shape — the caller
# doesn't act on the response either way. Converts PeerDescriptor (wire
# shape) back to PeerInfo (cluster.state's own native type) — rtt_ms/
# last_seen_ms aren't carried on the wire (see PeerDescriptor's own doc
# comment), 0 here matches merge_known_peers' own "unknown until this
# node's own next real gossip round" convention for a brand-new peer.
public sync fn on_peer_announce(payload: Array(Byte)) -> Array(Byte)
    PeerAnnounce: pa = PeerAnnounce.deserialize(payload)
    Array(PeerInfo): known = []
    Int: i = 0
    Int: n = pa.peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerDescriptor: d = pa.peers.get(i)
        known.append(PeerInfo(node_id: d.node_id, host: d.host, port: d.port, rtt_ms: 0, capacity: d.capacity, last_seen_ms: 0))
        i = i + 1
    cluster.state.merge_known_peers(g_node_id, known)
    return []

# Diff-gated: only announces when this node's OWN peer count actually
# changed since the last tick, rather than cluster.network.reannounce_
# ticker's own unconditional every-tick push — cheap and simple, but a
# same-tick swap (one peer leaves and a different one joins between two
# ticks without changing the COUNT) wouldn't trigger a re-announce.
# Accepted v1 gap, not hidden: self-heals on the next real membership
# change, and a departure is already announced immediately via a
# different path (on_admin_shutdown's own notify_departure fan-out).
# Starts at 0 ("never announced yet"/"no peers yet" are indistinguishable
# and don't need to be — with zero peers there's no one to announce to
# either way, announce_peers() would just be a no-op loop over an empty
# list). Module-level static initializers must be a literal (E016), not a
# computed sentinel like 0 - 1.
static Int: g_last_announced_peer_count = 0

# Background ticker — the actual "runs forever, decoupled from the
# caller" piece §6.2 describes, started via `start()` below. Only ever
# pushes a plain Int (RTT ms, or -1 on failure) — see this module's
# header comment for why a pointer-typed push (e.g. GossipRound itself)
# isn't safe yet.
stream ticker(Int)
    loop
        # Arc B5: a peerless node with a configured seed re-attempts the
        # join itself, on backoff, INSTEAD of running an ordinary gossip
        # round this tick (there is nothing to gossip with at 0 peers
        # anyway) — do_round() below is then just an empty-array no-op.
        match cluster.state.peer_count() == 0 and g_seed_port != 0
            true => try_reconnect_seed()
            false => ()
        Array(GossipRound): results = do_round()
        Int: i = 0
        Int: n = results.len()
        loop
            match i >= n
                true => break
                false => ()
            GossipRound: r = results.get(i)
            match r.ok
                true => push r.rtt_ms
                false => push (0 - 1)
            i = i + 1
        Int: current_peer_count = cluster.state.peer_count()
        match current_peer_count == g_last_announced_peer_count
            true => ()
            false =>
                announce_peers()
                g_last_announced_peer_count = current_peer_count
        os.time.sleep_millis(g_interval_ms)

# Named start_ticker rather than the more obvious `start` — `x.start` is
# an unconditional grammar keyword (the stream-start postfix operator,
# e.g. `s.start`, no parens), so `cluster.gossip.start()` from another
# module would parse as `.start` applied to `cluster.gossip` followed by
# an indirect call of the result, not a call to a function named `start`.
# Confirmed empirically (codegen error: "indirect call not yet supported
# ... StreamOp(...)") before renaming.
public sync fn start_ticker() -> ()
    start stream ticker
    return ()
