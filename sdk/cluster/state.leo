# cluster.state — Leonardo-facing wrapper for §9's four in-memory node
# structures (docs/distributed-scheduler-architecture.md §9): Peer
# Topography Ledger, Per-Peer Isolated Queues, Active Token Registry,
# Active Task Hash Table. The actual concurrent-safe storage lives in C
# (runtime/node_state.c) — Leonardo has no primitive for cross-thread
# mutual exclusion, so this module is a thin typed layer over
# runtime.core.ffi.NodeState, matching the same 3-layer shape net.tls uses
# over runtime.core.ffi.Tls.
#
# Scope note: this module builds and validates the four structures
# themselves. Wiring them into cluster.rpc's handle_one lambdas
# (on_join/on_slot/on_dispatch/...) is real scheduler business logic,
# left for §10 (placement decision) / §11 (fault tolerance).
#
# Multi-field lookups (get_peer, get_task) assemble their result from
# several single-field FFI getters, not one atomic call — there is no
# multi-out-param FFI convention anywhere in this codebase (see
# runtime.core.ffi.NodeState's own declarations, each returning exactly
# one value). Each single-field getter, and every CRUD op, IS atomic in
# C; only the "assemble several fields into one type" convenience here is
# a best-effort snapshot across calls, not a single atomic read of the
# whole record. list_peers() inherits the same caveat across the whole
# iteration.
#
# Every public fn here is `sync`, not the default modifier — this is a
# real fix, not a style choice. `runtime.core.ffi.NodeState`'s own FFI
# calls are already `extern sync` (guaranteed local), but a THIN
# default-modifier WRAPPER around a sync FFI call is NOT itself
# guaranteed local: the wrapper's own call SITE (e.g. `cluster.state.
# peer_count()` written inside some other function's body) is an
# ordinary Leonardo call, dispatched by whatever the scheduler decides
# for a default-modifier function — "any node in the cluster." A caller
# that reached this point already running locally would, if the
# scheduler picked a remote node for this call, silently get a
# DIFFERENT node's own peer/token/task state back — data attributed to
# the wrong node, not a crash, which is what makes it dangerous. Every
# structure here is inherently node-local bookkeeping (this node's own
# view of peers/tokens/tasks, backed by process-local mutex-protected C
# state) — there is no legitimate reading of "this node's own state,
# but answered by a different node," so `sync` is the correct contract
# everywhere in this module, not a narrow patch for one caller. Found
# via `driver.metrics.render()` (docs/driver-model.md §8): every
# function it calls here had this exact bug, which would have made a
# node's own `/metrics`/`/metrics/prometheus`/`/peers`/`/tasks` capable
# of silently reporting a DIFFERENT container's state under real
# multi-node scheduling load — see docs/status.md for the full writeup.
module cluster.state

import runtime.core.ffi.NodeState as NodeState
import runtime.core.ffi.Remote as Remote
import cluster.rpc
import core.uuid
import core.json

public type PeerInfo(node_id: String, host: String, port: Int, rtt_ms: Int, capacity: Int, last_seen_ms: Int)
public type TaskInfo(task_id: String, peer_id: String, last_heartbeat_ms: Int)
type StateError(message: String)

# ── 0. This node's identity ──────────────────────────────────────────────

# Tells the runtime this node's cluster id, which it puts in every task id
# it generates ("<node_id>-<boot_ms>-<seq>", docs/checkpoint-epic-c.md
# C-D6). Called by cluster.scheduler.configure.
public sync fn set_self_id(node_id: String) -> Bool
    return NodeState.leo_node_set_self_id(node_id)

# ── 1. Peer Topography Ledger ────────────────────────────────────────────

public sync fn upsert_peer(node_id: String, host: String, port: Int, rtt_ms: Int, capacity: Int) -> Bool
    return NodeState.leo_topo_upsert(node_id, host, port, rtt_ms, capacity)

# Telemetry merge, atomic in C under a single lock hold (unlike a
# get_peer + upsert_peer pair from Leonardo, which leaves a window where
# a concurrently removed peer gets resurrected by the write-back —
# flagged in code review). capacity/last_seen always refresh; host/port
# update only when genuinely advertised (host != "" and port > 0);
# rtt_ms is preserved. A peer NOT already known is a no-op — never
# admitted via telemetry exchange, only via upsert_peer (on_join) or
# merge_known_peers (cluster.gossip's peer-announce). See leo_topo_merge's
# doc comment in runtime/node_state.c for why (a real graceful-departure
# resurrection bug this used to have, found running
# runtime/demo_peer_departure.sh — docs/status.md).
public sync fn merge_peer_telemetry(node_id: String, host: String, port: Int, capacity: Int) -> Bool
    return NodeState.leo_topo_merge(node_id, host, port, capacity)

# ── AI node announcements (docs/agent-design.md AI-D6) ──────────────────
# An AI node announces the agents and models it runs, as JSON
# {"agents": ["m.A", ...], "models": [{"name": .., "sha256": ..}, ...]},
# in its join and its gossip samples; "" is a regular node.

public sync fn set_peer_ai(node_id: String, ai: String) -> Bool
    return NodeState.leo_topo_set_ai(node_id, ai)

# Gossip's failure detector (cluster.gossip.gossip_with): a round that
# timed out against `node_id`, returning how many in a row; a round it
# answered, ending the run.
public sync fn slow_round(node_id: String) -> Int
    return NodeState.leo_topo_slow_round(node_id)

public sync fn answered(node_id: String) -> Bool
    return NodeState.leo_topo_answered(node_id)

public sync fn peer_ai(node_id: String) -> String
    return NodeState.leo_topo_ai(node_id)

# This node's own announcement ("" unless it is an AI node).
public sync fn self_ai() -> String
    return NodeState.leo_ai_self_announcement()

# The models of an announcement, by name -> sha256.
sync fn models_of(ai: String) -> Array(JsonValue)
    Array(JsonValue): out = []
    match ai == ""
        true => return out
        false => ()
    match core.json.parse(ai)
        Err(e) => return out
        Ok(v: JsonValue) =>
            match v.get("models")
                None => return out
                Some(ms: JsonValue) =>
                    Int: i = 0
                    loop
                        match ms.at(i)
                            None => break
                            Some(m: JsonValue) =>
                                out.append(m)
                        i = i + 1
                    return out

sync fn field_text(v: JsonValue, key: String) -> String
    match v.get(key)
        None => return ""
        Some(f: JsonValue) =>
            match f.as_string()
                Some(t: String) => return t
                None => return ""

# Where the joiner's models clash with ours: "" when they don't, else
# why. One logical model name is one set of weights cluster-wide, so a
# resumed or nested agent can rely on it (docs/agent-design.md §1.3
# question 3): a name already known with another SHA256 is refused.
sync fn clash_with(joiner: String, theirs: Array(JsonValue), node: String, known: Array(JsonValue)) -> String
    Int: i = 0
    loop
        match i >= theirs.len()
            true => break
            false => ()
        String: name = field_text(theirs[i], "name")
        String: sha = field_text(theirs[i], "sha256")
        Int: j = 0
        loop
            match j >= known.len()
                true => break
                false => ()
            match field_text(known[j], "name") == name and field_text(known[j], "sha256") != sha
                true => return "model '" + name + "' has SHA256 " + sha + " on " + joiner + ", but " + field_text(known[j], "sha256") + " on " + node
                false => ()
            j = j + 1
        i = i + 1
    return ""

# The AI peers that announced model `model`, by node id.
public sync fn peers_running_model(model: String) -> Array(String)
    Array(String): out = []
    Array(PeerInfo): peers = list_peers()
    Int: i = 0
    loop
        match i >= peers.len()
            true => break
            false => ()
        Array(JsonValue): ms = models_of(peer_ai(peers[i].node_id))
        Int: j = 0
        loop
            match j >= ms.len()
                true => break
                false => ()
            match field_text(ms[j], "name") == model
                true =>
                    out.append(peers[i].node_id)
                    break
                false => ()
            j = j + 1
        i = i + 1
    return out

# Whether any known peer is an AI node.
public sync fn any_ai_peer() -> Bool
    Array(PeerInfo): peers = list_peers()
    Int: i = 0
    loop
        match i >= peers.len()
            true => break
            false => ()
        match peer_ai(peers[i].node_id) == ""
            false => return true
            true => ()
        i = i + 1
    return false

# Whether this node is an AI node running model `model`.
public sync fn self_runs_model(model: String) -> Bool
    Array(JsonValue): ms = models_of(self_ai())
    Int: j = 0
    loop
        match j >= ms.len()
            true => break
            false => ()
        match field_text(ms[j], "name") == model
            true => return true
            false => ()
        j = j + 1
    return false

public sync fn model_conflict(joiner: String, ai: String) -> String
    Array(JsonValue): theirs = models_of(ai)
    match theirs.len() == 0
        true => return ""
        false => ()
    String: mine = clash_with(joiner, theirs, "this node", models_of(self_ai()))
    match mine == ""
        false => return mine
        true => ()
    Array(PeerInfo): peers = list_peers()
    Int: k = 0
    loop
        match k >= peers.len()
            true => break
            false => ()
        match peers[k].node_id == joiner
            true => ()
            false =>
                String: c = clash_with(joiner, theirs, peers[k].node_id, models_of(peer_ai(peers[k].node_id)))
                match c == ""
                    false => return c
                    true => ()
        k = k + 1
    return ""

# Every removal of a peer (gossip's failed round, a graceful leave) also
# latches the remote calls pending on it, so a caller waiting on that node
# can decide it is lost (docs/checkpoint-epic-c.md C-D7).
public sync fn remove_peer(node_id: String) -> Bool
    Bool: removed = NodeState.leo_topo_remove(node_id)
    Remote.leo_pending_node_lost(node_id)
    return removed

# Anti-resurrection-friendly merge for cluster.gossip's peer-announce
# propagation (cluster.gossip.on_peer_announce): adds any peer in `known`
# that this ledger does not already contain and that isn't self_node_id —
# never touches an already-known entry. First-hand telemetry from this
# node's OWN gossip rounds (merge_peer_telemetry above) always wins over
# third-hand data relayed through a peer, so a stale/departed entry
# relayed before this node hears the real LeaveNotice can't overwrite
# anything real; it can only be added once and self-heals the moment this
# node's own gossip round dials it and gets a real RpcError (immediate
# eviction, same as any other departure — see cluster.gossip's own doc
# comment on that). Returns the count actually added (0 the common case,
# once a cluster's membership has settled).
public sync fn merge_known_peers(self_node_id: String, known: Array(PeerInfo)) -> Int
    Int: added = 0
    Int: i = 0
    Int: n = known.len()
    loop
        match i >= n
            true => break
            false => ()
        PeerInfo: p = known.get(i)
        match p.node_id == self_node_id or peer_exists(p.node_id)
            true => ()
            false =>
                upsert_peer(p.node_id, p.host, p.port, 0, p.capacity)
                added = added + 1
        i = i + 1
    return added

public sync fn peer_exists(node_id: String) -> Bool
    return NodeState.leo_topo_exists(node_id)

public sync fn peer_count() -> Int
    return NodeState.leo_topo_count()

public sync fn get_peer(node_id: String) -> Option(PeerInfo)
    match NodeState.leo_topo_exists(node_id)
        false => return None
        true =>
            Int: port = NodeState.leo_topo_port(node_id)
            match port == 0 - 1
                true => return None
                false =>
                    String: host = NodeState.leo_topo_host(node_id)
                    Int: rtt = NodeState.leo_topo_rtt(node_id)
                    Int: cap = NodeState.leo_topo_capacity(node_id)
                    Int: seen = NodeState.leo_topo_last_seen(node_id)
                    return Some(PeerInfo(node_id: node_id, host: host, port: port, rtt_ms: rtt, capacity: cap, last_seen_ms: seen))

# Iterates the ledger's current live entries. The table can be mutated by
# other callers between the count() and each node_id_at(i) — that's fine,
# it just means this degrades to "possibly fewer results than count()
# implied," never a crash or garbage entry.
public sync fn list_peers() -> Array(PeerInfo)
    Array(PeerInfo): out = []
    Int: n = NodeState.leo_topo_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                String: nid = NodeState.leo_topo_node_id_at(i)
                match nid == ""
                    true => ()
                    false =>
                        match get_peer(nid)
                            Some(p: PeerInfo) =>
                                out.append(p)
                            None => ()
                i = i + 1
    return out

# ── 2. Per-Peer Isolated Queues ──────────────────────────────────────────

public sync fn enqueue_for_peer(peer_id: String, data: Array(Byte)) -> Bool
    return NodeState.leo_queue_push(peer_id, data)

# A 0-length pop result means "nothing available" (empty queue or unknown
# peer) — same ambiguity net.tls.recv_bytes already accepts from
# leo_tls_recv, not a new one. No real §7 payload serializes to 0 bytes.
public sync fn dequeue_for_peer(peer_id: String) -> Option(Array(Byte))
    Array(Byte): item = NodeState.leo_queue_pop(peer_id)
    match item.len() == 0
        true => return None
        false => return Some(item)

public sync fn queue_len(peer_id: String) -> Int
    return NodeState.leo_queue_len(peer_id)

public sync fn queue_capacity() -> Int
    return NodeState.leo_queue_capacity()

# ── 3. Active Token Registry ─────────────────────────────────────────────

# Mirrors cluster.rpc.request_slot's own Result(Token) shape — this is the
# local structure-owning counterpart to that RPC call (§10.1 step 2: "B
# freezes those slots, returns a Token").
public sync fn issue_token(peer_id: String, slots: Int, ttl_ms: Int, outbound: Bool) -> Result(Token)
    String: token_id = core.uuid.generate()
    match NodeState.leo_token_issue(token_id, peer_id, slots, ttl_ms, outbound)
        false => return Err(StateError("token registry full or duplicate token_id"))
        true => return Ok(Token(token_id: token_id, peer_id: peer_id, slots: slots, ttl_ms: ttl_ms))

# Consumes one slot from an active token, returning the new remaining
# count, or None if the token is unknown/expired/already exhausted.
# §17 v2's async dispatch calls this once per outbound call — a token now
# gates concurrent in-flight calls, not just initial admission.
public sync fn consume_token_slot(token_id: String) -> Option(Int)
    Int: remaining = NodeState.leo_token_consume_slot(token_id)
    match remaining < 0
        true => return None
        false => return Some(remaining)

public sync fn revoke_token(token_id: String) -> Bool
    return NodeState.leo_token_revoke(token_id)

public sync fn token_valid(token_id: String) -> Bool
    return NodeState.leo_token_valid(token_id)

public sync fn token_count() -> Int
    return NodeState.leo_token_count()

# ── 4. Active Task Hash Table ────────────────────────────────────────────

public sync fn register_task(task_id: String, peer_id: String) -> Bool
    return NodeState.leo_task_register(task_id, peer_id)

public sync fn heartbeat_task(task_id: String) -> Bool
    return NodeState.leo_task_heartbeat(task_id)

public sync fn remove_task(task_id: String) -> Bool
    return NodeState.leo_task_remove(task_id)

public sync fn task_exists(task_id: String) -> Bool
    return NodeState.leo_task_exists(task_id)

public sync fn task_count() -> Int
    return NodeState.leo_task_count()

public sync fn get_task(task_id: String) -> Option(TaskInfo)
    match NodeState.leo_task_exists(task_id)
        false => return None
        true =>
            String: pid = NodeState.leo_task_peer_id(task_id)
            match pid == ""
                true => return None
                false =>
                    Int: hb = NodeState.leo_task_last_heartbeat(task_id)
                    return Some(TaskInfo(task_id: task_id, peer_id: pid, last_heartbeat_ms: hb))

# Iterates the hash table's current live entries via a slot cursor
# (next_slot/id_at_slot) — one 4096-slot pass total for the whole
# iteration, instead of the earlier Nth-live-entry contract that
# rescanned the table from slot 0 per index (O(N·4096) to list N tasks;
# flagged in code review). Same best-effort caveats as list_peers():
# concurrent mutation degrades to skipped/"" entries, never a crash or
# garbage. §12's cluster.observability /tasks endpoint is the first
# caller.
public sync fn list_tasks() -> Array(TaskInfo)
    Array(TaskInfo): out = []
    Int: slot = NodeState.leo_task_next_slot(0 - 1)
    loop
        match slot < 0
            true => break
            false =>
                String: tid = NodeState.leo_task_id_at_slot(slot)
                match tid == ""
                    true => ()
                    false =>
                        match get_task(tid)
                            Some(t: TaskInfo) =>
                                out.append(t)
                            None => ()
                slot = NodeState.leo_task_next_slot(slot)
    return out
