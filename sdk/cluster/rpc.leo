# cluster.rpc — operational protocol. See
# docs/distributed-scheduler-architecture.md §7 for the design: a fixed,
# hand-written set of 6 request/response operations (join, request_slot,
# dispatch_task, send_heartbeat, revoke_token, gossip_leave) built on top
# of net.tls (§3), cluster.protocol's wire header (§4.1), core.compress
# (§4.3, response body only — the request body travels uncompressed, per
# the wire layout's own asymmetry), and the compiler-generated
# serialize/deserialize/patch (§5). The op set stays fixed and
# hand-written; §17's remote execution rides ON TOP of it rather than
# replacing it: dispatch_task carries a qualified fn_name that the
# receiving node resolves in its Symbol Table and executes under the v1
# canonical ABI `fn(Array(Byte)) -> Array(Byte)` (see
# runtime.core.ffi.Remote). The full JIT-level "any signature, any
# function" mechanism (sig-driven marshalling, checksum-pinned code
# versions) remains future work.
#
# Wire body types below use Int/Float/Bool/Byte/String/Array(T)/Option(T)
# fields (§5's scope after Array/nested-type/Option support landed).
# Remaining deliberate scope boundary: UUID-shaped fields still carry
# core.uuid.generate()'s 36-char hex-dash String form, not the raw 16-byte
# Array(Byte) generate_bytes() returns — no functional need to change
# these now that Array(Byte) fields work; String is still what every
# on-the-wire log/debug print wants to show directly. dispatch_task's
# task payload, by contrast, genuinely wanted raw bytes all along — it now
# travels as Array(Byte) directly (was hex-encoded via
# crypto.encoding.to_hex/from_hex as a workaround before Array(Byte)
# fields were serde-compatible).
#
# recv_exact/handle_one/respond are `sync`, not the default modifier —
# found during the same sweep as cluster.state.leo's own header comment
# (see it for the full incident), but a NARROWER instance of it: these
# three, unlike the rest of this module, take a raw `TlsConnection`
# handle as a PARAMETER from an external caller (the accept loop in
# cluster.bootstrap.run()/tests' own demos) rather than creating one
# internally. A `TlsConnection` is a process-local handle, never
# serializable across nodes (same hazard docs/driver-model.md §7
# documents for `TcpConnection`'s own `private construct` marker, and
# the same bug already found+fixed in cluster.observability.handle_one).
# A default-modifier wrapper around it would let the (currently dormant)
# scheduler dispatch handle_one's OWN invocation to a different node,
# which would receive a foreign/nonexistent connection handle — real
# corruption, not just wrong data. `call()` and every `public fn`
# outbound RPC helper below it (join/request_slot/dispatch_task/...) are
# DELIBERATELY left at the default modifier: each creates its own
# TlsConnection internally via net.tls.connect and depends on nothing
# but its own explicit parameters, so it's genuinely fine — even by
# design — for the scheduler to run any of them on whichever node it
# chooses; that's cluster.rpc's whole point.
module cluster.rpc

import net.tls
import net.tcp
import cluster.protocol
import core.uuid
import core.compress
import core.bytes
import os.fs
import os.process
import runtime.core.ffi.Lease as Lease
import runtime.core.ffi.NodeState as NodeState

public type Peer(host: String, port: Int)
type RpcError(message: String)

# ── Wire body types ─────────────────────────────────────────────────────

# driver_sig: hex SHA256 of the joining node's loaded driver.globalmemory
# package (docs/driver-model.md §3.3) — every node in a cluster must run
# the identical `global`-variable driver, since the rendezvous-hash
# routing (§4.1) and its wire protocol assume every peer stores and
# serves keys identically. Checked one-directionally (the node being
# joined validates the joiner) — sufficient since every node validates
# whoever contacts it, so the invariant ends up symmetric across the
# whole cluster.
# ai: the joiner's AI node announcement (docs/agent-design.md AI-D6), JSON
# of its agents and models; "" for a regular node.
public type JoinRequest(cluster_name: String, node_id: String, host: String, port: Int, driver_sig: String, app_sig: String, lease_settings: String, ai: String)
# network_snapshot: cluster.network.ConfigSnapshot.serialize()'s bytes
# (empty on a rejection, or before Arc B's own accept-path wiring) — the
# late-join catch-up path for the network resource tree (Arc B, see
# docs/status.md): a joiner applies it exactly like a live wire message,
# via cluster.network.apply_snapshot, so late-join and steady-state
# propagation can never drift apart (both are apply_snapshot over the
# same shape). Array(Byte), matching this file's own convention for
# genuinely-binary payloads.
public type PeerExchange(accepted: Bool, node_id: String, cluster_name: String, reason: String, network_snapshot: Array(Byte), ai: String)

public type SlotRequest(node_id: String, n: Int)
public type Token(token_id: String, peer_id: String, slots: Int, ttl_ms: Int)

# fn_name: qualified "module.fn" name of the remote handler to execute —
# the v1 remote-execution ABI (canonical signature
# `public fn f(payload: Array(Byte)) -> Array(Byte)`, validated against
# the receiver's Symbol Table, never trusted from the wire). "" means
# ledger-only dispatch: register the task, execute nothing — the pre-§17
# behavior, kept so placement/ledger tests don't need a live handler.
public type DispatchRequest(token_id: String, task_id: String, fn_name: String, payload: Array(Byte))
public type Ack(ok: Bool, reason: String)

# dispatch_task's response: ok/reason mirror Ack; result carries the
# executed handler's returned bytes ("" fn_name or a failed dispatch →
# empty). A dedicated type rather than widening Ack — heartbeat/revoke/
# leave have no result payload and shouldn't pay for one. `code` says what
# happened (cluster.protocol.TASK_CODE_*, docs/checkpoint-epic-c.md C-D1);
# it is the last field because include/task_result_abi.h pins the layout.
public type TaskResult(ok: Bool, reason: String, result: Array(Byte), code: Int)

public type HeartbeatRequest(task_id: String)
public type RevokeRequest(token_id: String)
public type LeaveNotice(node_id: String)

# §6 gossip/telemetry (cluster.gossip). Used identically in both
# directions of one exchange_peers round trip — the response's host/port
# are left ""/0 and ignored by the caller, which already knows exactly
# who it dialed; only the response's capacity is meaningful.
public type PeerSample(node_id: String, host: String, port: Int, capacity: Int, ai: String)

# ── §17 v2: async fire-and-forget dispatch ────────────────────────────────
# caller_node_id, not a return address: the receiving node resolves the
# caller's current host/port from its OWN Peer Topography Ledger (already
# populated via join/gossip) rather than trusting an address embedded in
# the request — the same reasoning join's own peer registration already
# follows. task_id doubles as the async call's correlation UUID (the same
# value cluster.scheduler.call_remote registers with leo_pending_register)
# — one identifier, not two namespaces.
#
# parent_task_id and occurrence (docs/checkpoint-epic-d.md D-D2, D-D3):
# the task the call was made from ("" for a request's first remote hop),
# and which call of this function under that parent it is (1, 2, ...).
# The executor enters them into the task's context; the journal links
# the task to its parent with them. Appended last: a wire change, so
# every node of a cluster must run the same build of cluster.*.
#
# session_id: the HTTP session of the request the call serves ("" for
# none), from the caller's task context; the executor puts it in the
# task's (docs/http-session-design.md S-D3). Appended after them, the
# same kind of wire change.
public type AsyncDispatch(token_id: String, task_id: String, caller_node_id: String, fn_name: String, payload: Array(Byte), parent_task_id: String, occurrence: Int, session_id: String)

# The completion push: sent by the node that EXECUTED the call back to the
# ORIGINAL caller, as an ordinary inbound request on the caller's own
# accept loop (the original dispatch connection already closed after its
# immediate Ack — see AsyncDispatch's own comment and docs/sdk-runtime.md
# §17). task_id is the same correlation UUID AsyncDispatch carried.
# `code` is cluster.protocol.TASK_CODE_* (docs/checkpoint-epic-c.md C-D1):
# never ran, or ran and failed. Every node of a cluster must run the same
# build of cluster.*, since this is a wire change.
public type TaskResultNotice(task_id: String, ok: Bool, reason: String, result: Array(Byte), code: Int)

# ── Admin surface (CLI-driven `leonardo-c cluster list|shutdown|inspect`) ──
# Rides the SAME mTLS accept loop/port as every other op above — see
# cluster.protocol's own header comment on why (authenticated by the same
# cert the node already trusts, unlike the plain-HTTP read-only
# cluster.observability channel). Handler logic (reading cluster.state,
# flipping the node's "keep running" flag) lives in cluster.scheduler,
# matching every other on_* handler in this module — this module only owns
# wire types + routing, per its own header comment.

# requester carries no authorization weight (the mTLS cert already is the
# authorization) — it's here purely as an audit trail, so a node's own
# logs can show which CLI invocation asked.
public type AdminListRequest(requester: String)
public type AdminPeerInfo(node_id: String, host: String, port: Int, rtt_ms: Int, capacity: Int, last_seen_ms: Int)
public type AdminListResponse(self_node_id: String, peers: Array(AdminPeerInfo))

# ── Cluster-wide peer-topology propagation (cluster.gossip) ────────────────
# Minimal wire-safe peer descriptor: deliberately NOT cluster.state.PeerInfo
# (cluster.state already imports cluster.rpc, so the reverse import would be
# a module cycle) and deliberately NOT AdminPeerInfo-shaped either —
# rtt_ms/last_seen_ms are only meaningful to the node that itself measured
# them, not once relayed through a third node. Same module as
# AdminPeerInfo/AdminListResponse above (not cluster.gossip.leo, not
# cluster.state.leo) — this exact same-module Array(CustomType)-as-a-
# direct-field shape is what AdminListResponse already proves compiles and
# round-trips over the real wire.
#
# History: an early attempt defining this pair in cluster.gossip.leo instead
# (Array(cluster.state.PeerInfo), a cross-module nested-type-in-array
# combination) reproducibly hung on send in a real 4-container/4-process
# cluster. The hang was initially suspected to be caused by that cross-
# module nesting; it was not. The real root cause was a genuine compiler
# codegen bug, unrelated to module placement: the `[x] + var` array-
# concatenation fast path (compiler/src/codegen.rs, "Array concatenation"
# section) mutates its non-literal operand in place whenever that operand
# is a bare named variable, not just when it's a fresh temporary. cluster.
# gossip.announce_peers's `[route] + payload` (in cluster.rpc.driver_msg),
# reused across a loop sending to multiple peers, silently grew `payload`
# by one element on every iteration after the first — corrupting the
# serialized bytes before they even reached deserialize. Fixed by gating
# the fast path on the non-literal operand's expression shape (falls
# through to the safe leo_array_concat path for Ident/FieldAccess/Index
# operands); see docs/status.md and tests/repro_array_concat_reuse.leo.
# This type pair stays same-module (matching AdminPeerInfo/AdminListResponse)
# on its own merits, not as a workaround — the cross-module shape was never
# actually the problem.
public type PeerDescriptor(node_id: String, host: String, port: Int, capacity: Int)
public type PeerAnnounce(peers: Array(PeerDescriptor))

# scope: "self" (shut down only the node being talked to) or "all" (that
# node ALSO fans the shutdown out to every peer in its own ledger before
# shutting itself down — see on_admin_shutdown's own comment for why the
# fan-out happens server-side rather than the CLI client dialing every
# node itself).
public type AdminShutdownRequest(scope: String)

# metric: "" = every metric this node tracks (the same fields
# cluster.observability's `/metrics` already exposes); otherwise exactly
# one named metric ("peer_count" | "token_count" | "task_count"). `found`
# distinguishes "unknown metric name" from a legitimate value of 0 — the
# int fields alone can't carry that distinction.
public type AdminInspectRequest(metric: String)
public type AdminInspectResponse(node_id: String, peer_count: Int, token_count: Int, task_count: Int, found: Bool)

# docs/hot-deployment-design.md §8.1: new_app_path is a path on the
# TARGET node's own disk, not inline package bytes — recv_exact/
# cluster.rpc's own per-message cap (65536 bytes, see recv_exact's own
# comment below) is nowhere near enough for a real application package,
# and getting the new `.zip` onto that path (scp, a shared volume, a
# fetch-by-URL step) is deliberately left to the deploy tool, matching
# how `--driver=`/the app zip's own path already work at `main()`'s own
# boot time. `report` mirrors `leo_hotdeploy_apply`'s own returned
# String verbatim (module-by-module CHANGED/ADDED/REMOVED breakdown, see
# runtime.core.ffi.HotDeploy's header comment) so the operator sees
# exactly what moved even on success.
public type AdminHotDeployRequest(new_app_path: String)
public type AdminHotDeployResponse(ok: Bool, reason: String, report: String)

# ── Framing helpers ──────────────────────────────────────────────────────

# leo_tls_recv is a single SSL_read call — it can return fewer than n
# bytes (a short read). Unlike net.http's recv_all (read until the peer
# closes), an RPC connection is persistent, so this loops until exactly n
# bytes have accumulated or the peer closes early (in which case the
# caller's own length check surfaces the truncation as an error rather
# than silently proceeding with a short buffer).
#
# Each recv_bytes() request is capped at 65536 bytes — NEVER pass the
# full remaining `n - acc.len()` for a large `n`, even though it's
# "only" a hint SSL_read is free to under-fill: leo_tls_recv allocates
# a buffer sized to the REQUESTED amount before reading into it (see
# runtime/tls_ops.c's leo_tls_recv), so requesting the whole remaining
# target on every partial read means each of the O(n/actual_read_size)
# iterations allocates a buffer close to the FULL remaining size —
# total allocation volume O(n²), not O(n). Confirmed with an isolated
# 2-process repro: an uncapped request_slot/dispatch_task round trip
# carrying a 150,000-byte payload never completed inside 100s; capping
# each request the way this loop now does dropped it back to the
# ~2s fixed per-process startup floor, no scaling cost at all. See
# docs/status.md for the full investigation (found while building a
# distributed MapReduce demo with genuinely large per-chunk payloads —
# every payload this RPC layer had carried before was small enough to
# never approach this cliff).
sync fn recv_exact(conn: TlsConnection, n: Int) -> Array(Byte)
    Array(Byte): acc = []
    loop
        match acc.len() >= n
            true => break
            false =>
                Int: want = n - acc.len()
                match want > 65536
                    true =>
                        want = 65536
                    false => ()
                Array(Byte): chunk = conn.recv_bytes(want)
                match chunk.len() == 0
                    true => break
                    false =>
                        acc = acc.concat(chunk)
    return acc

# Generic client-side call: connect, send an uncompressed
# [RequestHeader][body], read back a fixed 22-byte ResponseHeader followed
# by its (always compressed, per §4.1) body, decompress, and translate the
# Status Code into Ok/Err. Always closes the connection before returning.
# ── LEO_TEST_PARTITION_FILE (docs/checkpoint-epic-e.md E-D9, test only) ──
# While the file it names exists, this node refuses every inbound cluster
# RPC and fails every outbound one, while the process and its tasks keep
# running: a healthy node the rest of the cluster sees as lost (gossip
# evicts it). Every cluster RPC goes through call/call_timeout and
# handle_one, so this is the whole network as the cluster sees it.
static String: g_partition_file = ""
static Bool: g_partition_read = false

public sync fn partitioned() -> Bool
    match g_partition_read
        false =>
            match os.process.env("LEO_TEST_PARTITION_FILE")
                Some(f: String) =>
                    g_partition_file = f
                None => ()
            g_partition_read = true
        true => ()
    match g_partition_file == ""
        true => return false
        false => return os.fs.exists(g_partition_file)

fn call(peer: Peer, ca_path: String, cert_path: String, key_path: String, op_code: Int, body: Array(Byte)) -> Result(Array(Byte))
    match partitioned()
        true => return Err(RpcError("connect to " + peer.host + " failed: partitioned (LEO_TEST_PARTITION_FILE)"))
        false => ()
    TlsConnection: conn = net.tls.connect(peer.host, peer.port, ca_path, cert_path, key_path) bail fn(e: NetError) => RpcError("connect to " + peer.host + " failed: " + e.message)
    return exchange(conn, op_code, body)

# call, bounded: connecting (TCP and handshake together) and each read of
# the answer give up after timeout_ms. For calls that must not wait on an
# unreachable peer, such as a lease renewal (docs/checkpoint-epic-e.md E2).
fn call_timeout(peer: Peer, ca_path: String, cert_path: String, key_path: String, op_code: Int, body: Array(Byte), timeout_ms: Int) -> Result(Array(Byte))
    match partitioned()
        true => return Err(RpcError("connect to " + peer.host + " failed: partitioned (LEO_TEST_PARTITION_FILE)"))
        false => ()
    TlsConnection: conn = net.tls.connect_timeout(peer.host, peer.port, ca_path, cert_path, key_path, timeout_ms) bail fn(e: NetError) => RpcError("connect to " + peer.host + " failed: " + e.message)
    conn.set_recv_timeout(timeout_ms)
    return exchange(conn, op_code, body)

# Sends one request on `conn` and reads its answer; closes `conn`.
fn exchange(conn: TlsConnection, op_code: Int, body: Array(Byte)) -> Result(Array(Byte))
    RequestHeader: req_h = RequestHeader(caller_id: core.uuid.generate_bytes(), op_code: op_code, body_length: body.len())
    conn.send_bytes(cluster.protocol.pack_request_header(req_h) + body)

    Array(Byte): resp_h_bytes = recv_exact(conn, 22)
    match resp_h_bytes.len() == 22
        false =>
            conn.close()
            return Err(RpcError("connection closed before response header"))
        true => ()

    ResponseHeader: resp_h = cluster.protocol.unpack_response_header(resp_h_bytes)
    Array(Byte): comp_body = recv_exact(conn, resp_h.comp_length)
    conn.close()

    match comp_body.len() == resp_h.comp_length
        false => return Err(RpcError("connection closed before full response body"))
        true => ()

    Array(Byte): plain = core.compress.decompress(comp_body)
    match resp_h.status_code == cluster.protocol.STATUS_SUCCESS
        true => return Ok(plain)
        false => return Err(RpcError(core.bytes.to_string(plain)))

# ── The 6 operations ─────────────────────────────────────────────────────

# This node's lease settings (docs/checkpoint-epic-e.md E-D8) in one
# canonical string. They must be the same on every node of a cluster:
# a replica judges an executor's lease by its own clock and its own
# LEO_LEASE_MS, so two nodes with different settings could each think
# the other's lease live (or lapsed) when it isn't. A join carries it,
# and the seed refuses a mismatch (cluster.scheduler.on_join).
public fn lease_settings() -> String
    return "renew_ms=" + (Lease.leo_lease_renew_ms() as String) + ";lease_ms=" + (Lease.leo_lease_ms() as String) + ";drift_pct=" + (Lease.leo_lease_drift_pct() as String) + ";cutoff_pct=" + (Lease.leo_lease_cutoff_pct() as String)

public fn join(seed: Peer, ca_path: String, cert_path: String, key_path: String, cluster_name: String, node_id: String, my_host: String, my_port: Int, driver_sig: String, app_sig: String) -> Result(PeerExchange)
    JoinRequest: req = JoinRequest(cluster_name: cluster_name, node_id: node_id, host: my_host, port: my_port, driver_sig: driver_sig, app_sig: app_sig, lease_settings: lease_settings(), ai: NodeState.leo_ai_self_announcement())
    Array(Byte): body = call(seed, ca_path, cert_path, key_path, cluster.protocol.OP_JOIN, req.serialize()) bail
    return Ok(PeerExchange.deserialize(body))

public fn request_slot(peer: Peer, ca_path: String, cert_path: String, key_path: String, node_id: String, n: Int) -> Result(Token)
    SlotRequest: req = SlotRequest(node_id: node_id, n: n)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_REQ_SLOT, req.serialize()) bail
    return Ok(Token.deserialize(body))

# fn_name "" = ledger-only dispatch (no execution); otherwise the receiver
# executes the named canonical handler and TaskResult.result carries its
# returned bytes. The caller blocks until the remote return — Leonardo's
# call model (CLAUDE.md: every call blocks the caller) applied across the
# wire.
public fn dispatch_task(peer: Peer, ca_path: String, cert_path: String, key_path: String, token_id: String, task_id: String, fn_name: String, payload: Array(Byte)) -> Result(TaskResult)
    DispatchRequest: req = DispatchRequest(token_id: token_id, task_id: task_id, fn_name: fn_name, payload: payload)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_DISPATCH, req.serialize()) bail
    return Ok(TaskResult.deserialize(body))

public fn send_heartbeat(peer: Peer, ca_path: String, cert_path: String, key_path: String, task_id: String) -> Result(Ack)
    HeartbeatRequest: req = HeartbeatRequest(task_id: task_id)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_HEARTBEAT, req.serialize()) bail
    return Ok(Ack.deserialize(body))

public fn revoke_token(peer: Peer, ca_path: String, cert_path: String, key_path: String, token_id: String) -> Result(Ack)
    RevokeRequest: req = RevokeRequest(token_id: token_id)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_TOKEN_REVOKE, req.serialize()) bail
    return Ok(Ack.deserialize(body))

public fn gossip_leave(peer: Peer, ca_path: String, cert_path: String, key_path: String, node_id: String) -> Result(Ack)
    LeaveNotice: req = LeaveNotice(node_id: node_id)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_GOSSIP_LEAVE, req.serialize()) bail
    return Ok(Ack.deserialize(body))

# §6 gossip: one pairwise telemetry exchange with `peer` — sends our own
# self-sample, gets theirs back in the same round trip. cluster.gossip
# owns the periodic-loop/ledger-update policy; this is only the wire
# mechanics, matching every other operation in this module.
# exchange_peers for gossip's failure detector (docs/driver-model.md
# §4.1): the same exchange, bounded by `timeout_ms` (the connect, the
# handshake and each read), its failure told apart. `slow`: the deadline
# passed while connecting, or the peer accepted the connection and then
# didn't answer in time; it may be alive and busy. Otherwise the peer
# refused or failed the connection: it is gone. `sample` is theirs when
# `ok`, else the one sent.
public type PeerReply(ok: Bool, slow: Bool, message: String, sample: PeerSample)

public fn exchange_peers_within(peer: Peer, ca_path: String, cert_path: String, key_path: String, self_sample: PeerSample, timeout_ms: Int) -> PeerReply
    match partitioned()
        true => return PeerReply(false, false, "connect to " + peer.host + " failed: partitioned (LEO_TEST_PARTITION_FILE)", self_sample)
        false => ()
    match net.tls.connect_timeout(peer.host, peer.port, ca_path, cert_path, key_path, timeout_ms)
        Err(e: NetError) =>
            return PeerReply(false, net.tls.is_timeout(e), "connect to " + peer.host + " failed: " + e.message, self_sample)
        Ok(conn: TlsConnection) =>
            Int: set = conn.set_recv_timeout(timeout_ms)
            match exchange(conn, cluster.protocol.OP_PEER_EXCHANGE, self_sample.serialize())
                Err(e: RpcError) => return PeerReply(false, true, e.message, self_sample)
                Ok(body: Array(Byte)) => return PeerReply(true, false, "", PeerSample.deserialize(body))

public fn exchange_peers(peer: Peer, ca_path: String, cert_path: String, key_path: String, self_sample: PeerSample) -> Result(PeerSample)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_PEER_EXCHANGE, self_sample.serialize()) bail
    return Ok(PeerSample.deserialize(body))

# ── §17 v2: async fire-and-forget dispatch ────────────────────────────────

# Sends the dispatch and returns as soon as the receiver Acks acceptance —
# it does NOT wait for execution. cluster.scheduler.call_remote is the
# caller-facing entry point that makes the overall call feel synchronous
# again (register + this + leo_pending_wait); this function is only the
# wire mechanics for the first leg, matching every other operation here.
public fn dispatch_task_async(peer: Peer, ca_path: String, cert_path: String, key_path: String, token_id: String, task_id: String, caller_node_id: String, fn_name: String, payload: Array(Byte), parent_task_id: String, occurrence: Int, session_id: String) -> Result(Ack)
    AsyncDispatch: req = AsyncDispatch(token_id: token_id, task_id: task_id, caller_node_id: caller_node_id, fn_name: fn_name, payload: payload, parent_task_id: parent_task_id, occurrence: occurrence, session_id: session_id)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_DISPATCH_ASYNC, req.serialize()) bail
    return Ok(Ack.deserialize(body))

# The second leg: pushes a completed task's result to the node that
# originally dispatched it. Called by the EXECUTING node once its spawned
# task finishes (cluster.scheduler.__run_and_push), against the caller
# resolved from the executor's own Peer Topography Ledger.
public fn notify_task_result(peer: Peer, ca_path: String, cert_path: String, key_path: String, task_id: String, code: Int, reason: String, result: Array(Byte)) -> Result(Ack)
    TaskResultNotice: req = TaskResultNotice(task_id: task_id, ok: code == cluster.protocol.TASK_CODE_OK, reason: reason, result: result, code: code)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_TASK_RESULT, req.serialize()) bail
    return Ok(Ack.deserialize(body))

# ── Admin surface ──────────────────────────────────────────────────────────

public fn admin_list(peer: Peer, ca_path: String, cert_path: String, key_path: String, requester: String) -> Result(AdminListResponse)
    AdminListRequest: req = AdminListRequest(requester: requester)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_ADMIN_LIST, req.serialize()) bail
    return Ok(AdminListResponse.deserialize(body))

public fn admin_shutdown(peer: Peer, ca_path: String, cert_path: String, key_path: String, scope: String) -> Result(Ack)
    AdminShutdownRequest: req = AdminShutdownRequest(scope: scope)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_ADMIN_SHUTDOWN, req.serialize()) bail
    return Ok(Ack.deserialize(body))

public fn admin_inspect(peer: Peer, ca_path: String, cert_path: String, key_path: String, metric: String) -> Result(AdminInspectResponse)
    AdminInspectRequest: req = AdminInspectRequest(metric: metric)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_ADMIN_INSPECT, req.serialize()) bail
    return Ok(AdminInspectResponse.deserialize(body))

public fn admin_hot_deploy(peer: Peer, ca_path: String, cert_path: String, key_path: String, new_app_path: String) -> Result(AdminHotDeployResponse)
    AdminHotDeployRequest: req = AdminHotDeployRequest(new_app_path: new_app_path)
    Array(Byte): body = call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_ADMIN_HOTDEPLOY, req.serialize()) bail
    return Ok(AdminHotDeployResponse.deserialize(body))

# ── Driver Model wire transport ──────────────────────────────────────────

# `payload` IS the body — no wrapper type, unlike every other op above:
# the currently-loaded driver owns this framing entirely (docs/driver-model.md
# §3.4), so cluster.rpc never decodes it, just carries it point-to-point to
# whichever peer a rendezvous hash selected as a key's owner.
# `route` is a 1-byte tag (cluster.protocol.DRIVER_MSG_ROUTE_*) prepended
# ahead of `payload` on the wire — OP_DRIVER_MSG is shared by every
# driver-style consumer of this point-to-point channel (driver.
# globalmemory's own GET/SET forwarding, cluster.network's resource-tree
# propagation), and this tag is how the receiving cluster.scheduler.
# on_driver_msg tells them apart before forwarding the REST of the bytes
# to whichever one actually owns this payload's format.
public fn driver_msg(peer: Peer, ca_path: String, cert_path: String, key_path: String, route: Int, payload: Array(Byte)) -> Result(Array(Byte))
    Array(Byte): tagged = [(route as Byte)] + payload
    return call(peer, ca_path, cert_path, key_path, cluster.protocol.OP_DRIVER_MSG, tagged)

# driver_msg, bounded by timeout_ms (call_timeout).
public fn driver_msg_timeout(peer: Peer, ca_path: String, cert_path: String, key_path: String, route: Int, payload: Array(Byte), timeout_ms: Int) -> Result(Array(Byte))
    Array(Byte): tagged = [(route as Byte)] + payload
    return call_timeout(peer, ca_path, cert_path, key_path, cluster.protocol.OP_DRIVER_MSG, tagged, timeout_ms)

# ── Server-side dispatch ─────────────────────────────────────────────────

# Reads exactly one request off an already-accepted connection, routes it
# by Op Code to the matching handler lambda, and writes back a compressed
# response. Scheduler business logic (what a node actually does when
# asked to reserve a slot, etc.) is entirely the caller's responsibility,
# supplied as lambdas — this module only owns the wire mechanics, matching
# §7's own framing ("Executes HOW... NOT routed through the scheduler's
# placement machinery"). An unrecognized Op Code responds with
# STATUS_ERROR rather than crashing.
public sync fn handle_one(conn: TlsConnection, on_join: fn(JoinRequest) -> PeerExchange, on_slot: fn(SlotRequest) -> Token, on_dispatch: fn(DispatchRequest) -> TaskResult, on_heartbeat: fn(HeartbeatRequest) -> Ack, on_revoke: fn(RevokeRequest) -> Ack, on_leave: fn(LeaveNotice) -> Ack, on_peer_exchange: fn(PeerSample) -> PeerSample, on_dispatch_async: fn(AsyncDispatch) -> Ack, on_task_result: fn(TaskResultNotice) -> Ack, on_admin_list: fn(AdminListRequest) -> AdminListResponse, on_admin_shutdown: fn(AdminShutdownRequest) -> Ack, on_admin_inspect: fn(AdminInspectRequest) -> AdminInspectResponse, on_admin_hotdeploy: fn(AdminHotDeployRequest) -> AdminHotDeployResponse, on_driver_msg: fn(Array(Byte)) -> Array(Byte)) -> Result(Bool)
    # Partitioned (LEO_TEST_PARTITION_FILE): no answer at all; the caller
    # sees the connection close.
    match partitioned()
        true => return Err(RpcError("partitioned (LEO_TEST_PARTITION_FILE)"))
        false => ()
    Array(Byte): req_h_bytes = recv_exact(conn, 22)
    match req_h_bytes.len() == 22
        false => return Err(RpcError("connection closed before request header"))
        true => ()

    RequestHeader: req_h = cluster.protocol.unpack_request_header(req_h_bytes)
    Array(Byte): body = recv_exact(conn, req_h.body_length)
    match body.len() == req_h.body_length
        false => return Err(RpcError("connection closed before full request body"))
        true => ()

    match req_h.op_code == cluster.protocol.OP_JOIN
        true => return respond(conn, on_join(JoinRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_REQ_SLOT
        true => return respond(conn, on_slot(SlotRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_DISPATCH
        true => return respond(conn, on_dispatch(DispatchRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_HEARTBEAT
        true => return respond(conn, on_heartbeat(HeartbeatRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_TOKEN_REVOKE
        true => return respond(conn, on_revoke(RevokeRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_GOSSIP_LEAVE
        true => return respond(conn, on_leave(LeaveNotice.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_PEER_EXCHANGE
        true => return respond(conn, on_peer_exchange(PeerSample.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_DISPATCH_ASYNC
        true => return respond(conn, on_dispatch_async(AsyncDispatch.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_TASK_RESULT
        true => return respond(conn, on_task_result(TaskResultNotice.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_ADMIN_LIST
        true => return respond(conn, on_admin_list(AdminListRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_ADMIN_SHUTDOWN
        true => return respond(conn, on_admin_shutdown(AdminShutdownRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_ADMIN_INSPECT
        true => return respond(conn, on_admin_inspect(AdminInspectRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_ADMIN_HOTDEPLOY
        true => return respond(conn, on_admin_hotdeploy(AdminHotDeployRequest.deserialize(body)).serialize())
        false => ()
    match req_h.op_code == cluster.protocol.OP_DRIVER_MSG
        true => return respond(conn, on_driver_msg(body))
        false => ()

    conn.send_bytes(fail_response(cluster.protocol.STATUS_ERROR, "unknown op_code"))
    return Ok(false)

sync fn respond(conn: TlsConnection, body: Array(Byte)) -> Result(Bool)
    Array(Byte): compressed = core.compress.compress(body)
    ResponseHeader: resp_h = ResponseHeader(task_id: core.uuid.generate_bytes(), status_code: cluster.protocol.STATUS_SUCCESS, comp_length: compressed.len())
    conn.send_bytes(cluster.protocol.pack_response_header(resp_h) + compressed)
    return Ok(true)

fn fail_response(status_code: Int, message: String) -> Array(Byte)
    Array(Byte): compressed = core.compress.compress(core.bytes.from_string(message))
    ResponseHeader: resp_h = ResponseHeader(task_id: core.uuid.generate_bytes(), status_code: status_code, comp_length: compressed.len())
    return cluster.protocol.pack_response_header(resp_h) + compressed
