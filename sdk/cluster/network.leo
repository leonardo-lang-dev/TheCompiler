# cluster.network — Arc B of the network I/O redesign (see docs/status.md):
# cluster-wide propagation of "who is listening on what port," so
# `net.tcp.listen(port).serve(handler)` becomes genuinely cluster-wide
# instead of binding only on the one node that called it. Purely internal
# driver bookkeeping — the only developer-facing call stays
# `net.tcp.listen(port).serve(handler)`; nothing here is ever imported by
# application code directly.
#
# Model: a hash-chained tree, Node -> Device -> NetworkInterface ->
# Address -> Port, stored in runtime.core.ffi.NetTopo (runtime/
# network_topo.c). Each row's hash is
# crypto.hashing.hash_str(parent_hash + ":" + own_data) — deterministic,
# no salt, giving cluster-wide-unique keys with no manual prefixing.
# Fixed sentinels ("__default__" device/interface name, "0.0.0.0" address)
# keep the chain stable, since the language surface never exposes
# device/interface/address selection to the developer — only `port` and
# `handler_qualified_name` ever vary per call.
#
# Deliberately no separate Node/Device/NetworkInterface/Address/Port
# Leonardo types (unlike this Arc's original design sketch): NetTopo's
# rows are already flat (hash/parent_hash/kind/data/origin/handler), and
# nothing in this module ever passes a "Device" or "Address" value across
# a function boundary on its own — only a whole ConfigEntry (one row) or
# a whole ConfigSnapshot (every row) ever needs a real Leonardo type
# (serialize/deserialize/patch). Five thin wrapper types with no method of
# their own would be pure ceremony.
#
# Two explicit phases: configuration (replicated desired state, this
# module) vs. execution (each node's own local bind, apply_entry's own
# KIND_PORT branch below). Propagation is event-driven (push on change,
# `configure`'s own last step) with a coarse periodic re-broadcast purely
# as a missed-message safety net (matching cluster.gossip's own ticker
# precedent) — never a primary reconciliation loop.
#
# Every function here is `sync`, matching sdk/cluster/state.leo's own
# header comment (see there for the full incident). Includes functions
# that make an explicit outbound RPC fan-out (`push_to_peers`) — that
# call is correctly cross-node, a deliberate network operation, not the
# bug; what's NOT correct is leaving the function's OWN invocation
# schedulable elsewhere, since it reads this node's OWN `cluster.state.
# list_peers()`/`g_node_id`/etc. before ever reaching the RPC loop. A
# `sync` caller doesn't make its own callees local by association —
# `push_to_peers` needed the fix on its own declaration, not for free
# from `configure` above it also being `sync`.
module cluster.network

import runtime.core.ffi.NetTopo as NetTopo
import crypto.hashing
import cluster.state
import cluster.rpc
import cluster.protocol
import os.time

# Local execution of a mirrored KIND_PORT entry (the Integration point,
# docs/status.md): resolves handler_qualified_name back to a callable via
# the Symbol Table, binds the port (driver-first, direct-FFI fallback),
# and serves — entirely in C (scheduler.c), since Leonardo itself has no
# primitive for "turn a runtime string into a callable function value."
# Declared locally, not in runtime.core.ffi.* — this is scheduler.c's own
# Symbol Table machinery, matching net.tcp.leo's "driver-dispatch FFI
# stays local" convention. Returns false (log-and-skip, never a crash) if
# the handler can't be resolved (an unregistered name — stale build on
# one node, or a name that was never a genuinely captureless top-level
# fn to begin with) or the bind/serve fails.
extern sync
    fn leo_network_driver_execute_local_port(port: Int, handler_qualified_name: String) -> Bool

public const Int: KIND_NODE   = 0
public const Int: KIND_DEVICE = 1
public const Int: KIND_IFACE  = 2
public const Int: KIND_ADDR   = 3
public const Int: KIND_PORT   = 4

const String: SENTINEL_DEVICE_NAME = "__default__"
const String: SENTINEL_IFACE_NAME  = "__default__"
const String: SENTINEL_ADDR        = "0.0.0.0"

# One row of the tree, wire-shaped — the unit both `configure`'s
# event-driven push and `snapshot`'s full late-join catch-up travel as.
type ConfigEntry(hash: String, parent_hash: String, kind: Int, data: String,
                  origin_node_id: String, handler_qualified_name: String)
type ConfigSnapshot(entries: Array(ConfigEntry))

# Set once via configure_cluster (B6: driver.loader.bootstrap(), through
# driver.network.configure_cluster) — mirrors cluster.gossip's own
# static-config-only shape (a stream/ticker body has no parameter-passing
# mechanism, so config can only ever be read from statics; kept
# consistent here even though this module's own reannounce_ticker is the
# only stream, for the same "one calling convention" reasoning gossip.leo
# documents).
static String: g_node_id   = ""
static String: g_ca_path   = ""
static String: g_cert_path = ""
static String: g_key_path  = ""

# Disconnect/reconnect edge detection (Arc B5): diffed once per
# reannounce_ticker iteration against cluster.state.peer_count().
static Bool: g_was_connected = false

public sync fn configure_cluster(node_id: String, ca_path: String, cert_path: String, key_path: String) -> ()
    g_node_id = node_id
    g_ca_path = ca_path
    g_cert_path = cert_path
    g_key_path = key_path
    return ()

sync fn chain_hash(parent_hash: String, own_data: String) -> String
    return (crypto.hashing.hash_str(parent_hash + ":" + own_data) as String)

sync fn as_entry(hash: String) -> ConfigEntry
    return ConfigEntry(
        hash: hash,
        parent_hash: NetTopo.leo_nettopo_get_parent_hash(hash),
        kind: NetTopo.leo_nettopo_get_kind(hash),
        data: NetTopo.leo_nettopo_get_data(hash),
        origin_node_id: NetTopo.leo_nettopo_get_origin_node_id(hash),
        handler_qualified_name: NetTopo.leo_nettopo_get_handler_qualified_name(hash)
    )

sync fn upsert_local(hash: String, parent_hash: String, kind: Int, data: String,
                 handler_qualified_name: String) -> ()
    NetTopo.leo_nettopo_upsert_entry(hash, parent_hash, kind, data, g_node_id, handler_qualified_name)
    return ()

# Registers this node's own binding of `port` (the Integration point:
# net.tcp.TcpListener.serve()'s own body calls this, after binding
# locally, with the compiler-resolved qualified name of the handler it
# was just given) and propagates the whole chain to every currently
# known peer. Idempotent: re-registering the same port re-derives the
# identical hashes and just re-pushes, no duplication (NetTopo's own
# upsert-by-hash contract).
public sync fn configure(port: Int, handler_qualified_name: String) -> ()
    String: node_hash = chain_hash("", g_node_id)
    upsert_local(node_hash, "", KIND_NODE, g_node_id, "")

    String: device_hash = chain_hash(node_hash, SENTINEL_DEVICE_NAME)
    upsert_local(device_hash, node_hash, KIND_DEVICE, SENTINEL_DEVICE_NAME, "")

    String: iface_hash = chain_hash(device_hash, SENTINEL_IFACE_NAME)
    upsert_local(iface_hash, device_hash, KIND_IFACE, SENTINEL_IFACE_NAME, "")

    String: addr_hash = chain_hash(iface_hash, SENTINEL_ADDR)
    upsert_local(addr_hash, iface_hash, KIND_ADDR, SENTINEL_ADDR, "")

    String: port_hash = chain_hash(addr_hash, (port as String))
    upsert_local(port_hash, addr_hash, KIND_PORT, (port as String), handler_qualified_name)

    Array(ConfigEntry): chain = [
        as_entry(node_hash), as_entry(device_hash), as_entry(iface_hash),
        as_entry(addr_hash), as_entry(port_hash)
    ]
    push_to_peers(chain)
    return ()

sync fn push_to_peers(entries: Array(ConfigEntry)) -> ()
    ConfigSnapshot: snap = ConfigSnapshot(entries: entries)
    Array(Byte): payload = snap.serialize()
    Array(PeerInfo): peers = cluster.state.list_peers()
    Int: i = 0
    Int: n = peers.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = peers.get(i)
        Peer: target = Peer(host: p.host, port: p.port)
        match cluster.rpc.driver_msg(target, g_ca_path, g_cert_path, g_key_path,
                                      cluster.protocol.DRIVER_MSG_ROUTE_NETWORK, payload)
            Err(e: RpcError) => () # unreachable peer — gossip's own ticker will evict it
            Ok(_) => ()
        i = i + 1
    return ()

# Idempotency gate first: an entry whose origin is THIS node is our own
# already-applied state re-arriving (the periodic reannounce reaching a
# peer that echoes it back via a later full snapshot exchange, or simply
# our own push_to_peers being replayed) — applying it again is at best
# redundant, at worst an infinite re-push loop if it were ever re-
# propagated. Every other entry is upserted into the local read-only
# mirror. v1 "reach" is unconditional (every current cluster member mirrors
# every peer's port) — a named, simple later extension point, not a
# rearchitecture.
#
# A KIND_PORT row is executed locally (bind + serve, the Integration
# point) ONLY the first time this hash is ever seen — checked BEFORE the
# upsert below, since upsert_entry's own idempotent-by-hash contract would
# otherwise make this indistinguishable from a re-announce of the exact
# same port (cluster.network's own reannounce_ticker re-pushes the WHOLE
# snapshot every ~60s as a missed-message safety net): re-executing an
# already-bound port would attempt a second bind() on the same port
# number and fail loudly for no reason. A failed local execution
# (unresolvable handler name, port already in use for some other reason,
# etc.) is logged-and-skipped by leo_network_driver_execute_local_port
# itself — this call site doesn't need its own error handling.
public sync fn apply_entry(e: ConfigEntry) -> ()
    match e.origin_node_id == g_node_id
        true => return ()
        false => ()
    Bool: already_known = NetTopo.leo_nettopo_exists(e.hash)
    NetTopo.leo_nettopo_upsert_entry(e.hash, e.parent_hash, e.kind, e.data,
                                      e.origin_node_id, e.handler_qualified_name)
    match already_known or e.kind != KIND_PORT
        true => ()
        false =>
            match e.data as Int
                Ok(port: Int) =>
                    match leo_network_driver_execute_local_port(port, e.handler_qualified_name)
                        true => NetTopo.leo_nettopo_set_locally_bound(e.hash, true)
                        false => ()
                Err(bad: String) => ()
    return ()

# Same-machine failover (docs/status.md): scans every KIND_PORT row this
# node knows about (regardless of origin — see this function's own doc
# comment on WHY it's not scoped to whichever peer just departed) and
# retries `leo_network_driver_execute_local_port` for any that aren't
# `locally_bound` yet. Idempotent and cheap to call repeatedly: a row
# already bound here is skipped outright (no redundant bind attempt), and
# a row still held by another node on the same host just fails the same
# way it did last time (leo_network_driver_execute_local_port's own
# "log-and-skip, never a crash" contract).
#
# Deliberately NOT scoped to a specific departed node_id, even though
# both call sites below know one: keying the retry set on "origin ==
# the peer that just left" only covers ONE failover hop correctly. If
# node B takes over a port originally declared by node A, the row's
# `origin_node_id` still reads "A" — retry never rewrites provenance,
# `origin_node_id` means "who introduced this to the cluster," not "who
# currently serves it." A SECOND failover
# (B now dies, C should take over) would then never match "origin == B"
# — nothing to retry, and C never takes over. Retrying every not-yet-
# locally-bound row sidesteps that entirely: it doesn't matter who just
# left, only whether THIS node still has unfinished business.
sync fn retry_unbound_local_ports() -> ()
    Int: n = NetTopo.leo_nettopo_list_all_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: h = NetTopo.leo_nettopo_list_all_hash_at(i)
        match NetTopo.leo_nettopo_get_kind(h) == KIND_PORT and not NetTopo.leo_nettopo_get_locally_bound(h)
            false => ()
            true =>
                String: data = NetTopo.leo_nettopo_get_data(h)
                match data as Int
                    Ok(port: Int) =>
                        String: handler = NetTopo.leo_nettopo_get_handler_qualified_name(h)
                        match leo_network_driver_execute_local_port(port, handler)
                            true => NetTopo.leo_nettopo_set_locally_bound(h, true)
                            false => ()
                    Err(bad: String) => ()
        i = i + 1
    return ()

# Public entry point for the "detected via gossip" trigger
# (cluster.gossip.gossip_with's own peer-eviction call site, right next
# to cluster.state.remove_peer) — reacts to a specific peer's departure
# by immediately retrying any not-yet-bound port, instead of waiting up
# to 60s for reannounce_ticker's own periodic safety-net pass to get to
# it. `node_id` isn't used to scope the retry (see retry_unbound_local_
# ports' own doc comment) — it's kept as a parameter purely so the call
# site (and anyone reading a future log line here) is self-documenting
# about WHY a retry pass is happening right now.
public sync fn on_peer_departed(node_id: String) -> ()
    retry_unbound_local_ports()
    return ()

public sync fn apply_snapshot(snap: ConfigSnapshot) -> ()
    Int: i = 0
    Int: n = snap.entries.len()
    loop
        match i >= n
            true => break
            false => ()
        apply_entry(snap.entries.get(i))
        i = i + 1
    return ()

# Whole-table snapshot — shared by the late-join catch-up path
# (PeerExchange.network_snapshot) and the periodic reannounce below, so
# the two can never drift apart (both are `apply_snapshot` over the exact
# same shape).
public sync fn snapshot() -> ConfigSnapshot
    Array(ConfigEntry): out = []
    Int: n = NetTopo.leo_nettopo_list_all_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        out.append(as_entry(NetTopo.leo_nettopo_list_all_hash_at(i)))
        i = i + 1
    return ConfigSnapshot(entries: out)

# Server side of the OP_DRIVER_MSG / DRIVER_MSG_ROUTE_NETWORK channel
# (cluster.scheduler.on_driver_msg's own route dispatch) — an ordinary
# Leonardo call, not leo_task_invoke's qualified-name reflection: unlike
# the swappable driver.globalmemory package, cluster.network is a fixed
# SDK module, always present on every node. No meaningful response is
# needed (the caller doesn't act on it either way), so this returns an
# empty ack, matching driver.globalmemory.on_wire_message's own shape for
# a symmetric on_driver_msg dispatch signature.
public sync fn on_wire_message(payload: Array(Byte)) -> Array(Byte)
    apply_snapshot(ConfigSnapshot.deserialize(payload))
    return []

sync fn contains_string(arr: Array(String), s: String) -> Bool
    Int: i = 0
    Int: n = arr.len()
    loop
        match i >= n
            true => break
            false => ()
        match arr.get(i) == s
            true => return true
            false => ()
        i = i + 1
    return false

# Disconnect handling (Arc B5): on the true->false peer_count edge,
# releases every locally-mirrored entry whose origin is a peer (this
# node's OWN entries — its own listen() calls — are its own resource,
# kept regardless of who else is reachable). Two passes (collect origins
# to remove, THEN remove) rather than removing while scanning
# list_all_hash_at — NetTopo's own Nth-live-entry indexing is only a
# best-effort snapshot, not stable across concurrent mutation, and
# mutating mid-scan here would shift later indices under our own feet,
# silently skipping entries in the same pass. A reconnect needs no
# action here — the next successful join (gossip's own backoff-retry)
# already re-applies the full snapshot via PeerExchange.network_snapshot,
# treating it exactly like a fresh join.
#
# Same-machine failover (docs/status.md) interaction: `leo_nettopo_
# remove_subtree` itself now refuses to drop a `locally_bound` row even
# when its origin matches — if THIS node already took over a departed
# peer's port (on_peer_departed's immediate retry runs first, since it
# fires off the very same failed gossip round that eventually also drives
# this function's own peer_count()==0 edge on the slower 60s tick), the
# socket is genuinely still open and serving; dropping the row here would
# desync NetTopo from what's actually running, invisible to a later-
# joining node.
sync fn release_peer_mirrored_entries() -> ()
    Array(String): origins = []
    Int: n = NetTopo.leo_nettopo_list_all_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: h = NetTopo.leo_nettopo_list_all_hash_at(i)
        String: origin = NetTopo.leo_nettopo_get_origin_node_id(h)
        match origin == g_node_id or origin == "" or contains_string(origins, origin)
            true => ()
            false => origins.append(origin)
        i = i + 1
    Int: j = 0
    Int: m = origins.len()
    loop
        match j >= m
            true => break
            false => ()
        NetTopo.leo_nettopo_remove_subtree(origins.get(j))
        j = j + 1
    return ()

# Background ticker — coarse (60s) missed-message safety net only, never
# the primary reconciliation path (that's configure()'s own event-driven
# push). Only ever pushes a plain Int, same reasoning cluster.gossip's own
# ticker documents (Stream(T)'s raw-memcpy push has no validated ownership
# story for a pointer-typed element).
stream reannounce_ticker(Int)
    loop
        Int: peer_count = cluster.state.peer_count()
        match g_was_connected and peer_count == 0
            true => release_peer_mirrored_entries()
            false => ()
        g_was_connected = peer_count > 0
        match peer_count > 0
            true => push_to_peers(snapshot().entries)
            false => ()
        # Same-machine failover safety net (docs/status.md): the primary
        # reaction is on_peer_departed's event-driven call from cluster.
        # gossip's own eviction site — this tick just covers anything that
        # slipped past that (a departure this node's own gossip round
        # never directly observed, e.g. a peer only reachable through a
        # third node).
        retry_unbound_local_ports()
        push 1
        os.time.sleep_millis(60000)

public sync fn start_reannounce_ticker() -> ()
    start stream reannounce_ticker
    return ()
