# sdk_cluster_state_test.leo — cluster.state's Leonardo-facing API over
# §9's four in-memory node structures (Peer Topography Ledger, Per-Peer
# Isolated Queues, Active Token Registry, Active Task Hash Table). See
# docs/distributed-scheduler-architecture.md §9.
#
# Concurrency-safety of the underlying C engine (runtime/node_state.c) is
# validated separately by runtime/node_state_test.c's pthread stress
# tests, not here — this file exercises single-process functional
# correctness of the Leonardo-facing wrapper layer only.

module tests.sdk_cluster_state_test

import cluster.state
import cluster.rpc
import os.time
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Peer Topography Ledger ─────────────────────────────────────────────
    t.assert_true("upsert_peer node-a", cluster.state.upsert_peer("node-a", "10.0.0.1", 9000, 42, 8))
    t.assert_true("peer_exists node-a", cluster.state.peer_exists("node-a"))

    match cluster.state.get_peer("node-a")
        Some(p: PeerInfo) =>
            t.assert_eq_string("get_peer host", p.host, "10.0.0.1")
            t.assert_eq_int("get_peer port", p.port, 9000)
            t.assert_eq_int("get_peer rtt_ms", p.rtt_ms, 42)
            t.assert_eq_int("get_peer capacity", p.capacity, 8)
        None => t.assert_true("get_peer node-a found", false)

    match cluster.state.get_peer("no-such-peer")
        Some(p: PeerInfo) => t.assert_true("get_peer unknown unexpectedly Some", false)
        None => t.assert_true("get_peer unknown correctly None", true)

    t.assert_true("upsert_peer node-b", cluster.state.upsert_peer("node-b", "10.0.0.2", 9001, 10, 4))
    t.assert_true("peer_count == 2", cluster.state.peer_count() == 2)

    Array(PeerInfo): peers = cluster.state.list_peers()
    t.assert_eq_int("list_peers count", peers.len(), 2)

    t.assert_true("remove_peer node-b", cluster.state.remove_peer("node-b"))
    t.assert_true("peer_count == 1 after remove", cluster.state.peer_count() == 1)
    t.assert_true("remove_peer already-gone fails", cluster.state.remove_peer("node-b") == false)

    # ── merge_known_peers (cluster.gossip's peer-announce propagation) ──────
    # Table currently holds exactly "node-a" (see above).

    # Skips an entry whose node_id equals self_node_id — never adds self.
    Array(PeerInfo): known_self = [PeerInfo(node_id: "node-self", host: "1.2.3.4", port: 1, rtt_ms: 0, capacity: 0, last_seen_ms: 0)]
    t.assert_eq_int("merge_known_peers skips self: added count", cluster.state.merge_known_peers("node-self", known_self), 0)
    t.assert_true("merge_known_peers skips self: not inserted", cluster.state.peer_exists("node-self") == false)

    # Skips an already-known node_id, and never overwrites its existing
    # telemetry with the (deliberately different) relayed values.
    Array(PeerInfo): known_existing = [PeerInfo(node_id: "node-a", host: "9.9.9.9", port: 1, rtt_ms: 999, capacity: 999, last_seen_ms: 0)]
    t.assert_eq_int("merge_known_peers skips already-known: added count", cluster.state.merge_known_peers("node-self", known_existing), 0)
    match cluster.state.get_peer("node-a")
        Some(p: PeerInfo) =>
            t.assert_eq_string("merge_known_peers never overwrites host", p.host, "10.0.0.1")
            t.assert_eq_int("merge_known_peers never overwrites port", p.port, 9000)
        None => t.assert_true("node-a still present after merge attempt", false)

    # Adds a genuinely new entry; new entries get rtt_ms=0 (unknown until
    # this node's own next real gossip round), matching on_join's convention.
    Array(PeerInfo): known_new = [PeerInfo(node_id: "node-merged", host: "10.0.0.9", port: 9009, rtt_ms: 777, capacity: 3, last_seen_ms: 0)]
    t.assert_eq_int("merge_known_peers adds new: added count", cluster.state.merge_known_peers("node-self", known_new), 1)
    match cluster.state.get_peer("node-merged")
        Some(p: PeerInfo) =>
            t.assert_eq_string("merged peer host", p.host, "10.0.0.9")
            t.assert_eq_int("merged peer port", p.port, 9009)
            t.assert_eq_int("merged peer capacity", p.capacity, 3)
            t.assert_eq_int("merged peer rtt_ms starts at 0, not the relayed value", p.rtt_ms, 0)
        None => t.assert_true("node-merged present after merge", false)

    # A single call mixing self/already-known/new only counts the new one.
    Array(PeerInfo): known_mixed = [
        PeerInfo(node_id: "node-self", host: "", port: 0, rtt_ms: 0, capacity: 0, last_seen_ms: 0),
        PeerInfo(node_id: "node-a", host: "", port: 0, rtt_ms: 0, capacity: 0, last_seen_ms: 0),
        PeerInfo(node_id: "node-merged-2", host: "10.0.0.10", port: 9010, rtt_ms: 0, capacity: 1, last_seen_ms: 0)
    ]
    t.assert_eq_int("merge_known_peers mixed batch: added count", cluster.state.merge_known_peers("node-self", known_mixed), 1)
    t.assert_true("merge_known_peers mixed batch: node-merged-2 added", cluster.state.peer_exists("node-merged-2"))
    t.assert_eq_int("peer_count reflects both merged peers", cluster.state.peer_count(), 3)

    cluster.state.remove_peer("node-merged")
    cluster.state.remove_peer("node-merged-2")

    # ── Per-Peer Isolated Queues ────────────────────────────────────────────
    t.assert_true("enqueue_for_peer 1", cluster.state.enqueue_for_peer("peer-x", [1 as Byte, 2 as Byte]))
    t.assert_true("enqueue_for_peer 2", cluster.state.enqueue_for_peer("peer-x", [3 as Byte]))
    t.assert_eq_int("queue_len after 2 pushes", cluster.state.queue_len("peer-x"), 2)

    match cluster.state.dequeue_for_peer("peer-x")
        Some(item: Array(Byte)) =>
            t.assert_eq_int("dequeue_for_peer first item length", item.len(), 2)
            t.assert_true("dequeue_for_peer first item bytes", item.get(0) == 1 and item.get(1) == 2)
        None => t.assert_true("dequeue_for_peer first item present", false)

    match cluster.state.dequeue_for_peer("peer-x")
        Some(item: Array(Byte)) => t.assert_eq_int("dequeue_for_peer second item length", item.len(), 1)
        None => t.assert_true("dequeue_for_peer second item present", false)

    match cluster.state.dequeue_for_peer("peer-x")
        Some(item: Array(Byte)) => t.assert_true("dequeue_for_peer on drained queue unexpectedly Some", false)
        None => t.assert_true("dequeue_for_peer on drained queue correctly None", true)

    match cluster.state.dequeue_for_peer("never-pushed-to")
        Some(item: Array(Byte)) => t.assert_true("dequeue_for_peer unknown peer unexpectedly Some", false)
        None => t.assert_true("dequeue_for_peer unknown peer correctly None", true)

    # backpressure: fill the queue to capacity, confirm the next push is
    # rejected, then confirm draining one slot makes room again.
    Int: cap = cluster.state.queue_capacity()
    Int: i = 0
    Bool: all_pushed = true
    loop
        match i >= cap
            true => break
            false => ()
        match cluster.state.enqueue_for_peer("peer-full", [9 as Byte])
            true => ()
            false =>
                all_pushed = false
        i = i + 1
    t.assert_true("filled queue to capacity", all_pushed)
    t.assert_true("push past capacity rejected", cluster.state.enqueue_for_peer("peer-full", [9 as Byte]) == false)

    match cluster.state.dequeue_for_peer("peer-full")
        Some(item: Array(Byte)) => t.assert_true("drained one slot", true)
        None => t.assert_true("drained one slot present", false)
    t.assert_true("push after drain succeeds", cluster.state.enqueue_for_peer("peer-full", [9 as Byte]))

    # ── Active Token Registry ───────────────────────────────────────────────
    match cluster.state.issue_token("peer-a", 4, 30000, true)
        Err(e: StateError) => t.assert_true("issue_token succeeds", false)
        Ok(tok: Token) =>
            t.assert_eq_string("issued token peer_id", tok.peer_id, "peer-a")
            t.assert_eq_int("issued token slots", tok.slots, 4)
            t.assert_true("issued token is valid", cluster.state.token_valid(tok.token_id))

            # §17 v2: consume_token_slot decrements one slot per outbound
            # call, down to exhaustion, then reports None.
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("first consume succeeds", false)
                Some(r1: Int) => t.assert_eq_int("first consume leaves 3", r1, 3)
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("second consume succeeds", false)
                Some(r2: Int) => t.assert_eq_int("second consume leaves 2", r2, 2)
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("third consume succeeds", false)
                Some(r3: Int) => t.assert_eq_int("third consume leaves 1", r3, 1)
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("fourth consume succeeds", false)
                Some(r4: Int) => t.assert_eq_int("fourth consume leaves 0", r4, 0)
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("exhausted token consume returns None", true)
                Some(r5: Int) => t.assert_true("exhausted token consume unexpectedly succeeded", false)
            t.assert_true("token still valid at 0 slots", cluster.state.token_valid(tok.token_id))

            t.assert_true("revoke_token succeeds", cluster.state.revoke_token(tok.token_id))
            t.assert_true("token invalid after revoke", cluster.state.token_valid(tok.token_id) == false)
            match cluster.state.consume_token_slot(tok.token_id)
                None => t.assert_true("consume on revoked token returns None", true)
                Some(r6: Int) => t.assert_true("consume on revoked token unexpectedly succeeded", false)

    # real TTL expiry round-trip: a tiny ttl_ms, sleep past it, confirm expired
    match cluster.state.issue_token("peer-b", 1, 10, false)
        Err(e: StateError) => t.assert_true("issue_token (ttl test) succeeds", false)
        Ok(tok2: Token) =>
            t.assert_true("freshly issued token valid", cluster.state.token_valid(tok2.token_id))
            os.time.sleep_millis(30)
            t.assert_true("token expired after ttl elapses", cluster.state.token_valid(tok2.token_id) == false)

    # ── Active Task Hash Table ──────────────────────────────────────────────
    t.assert_true("register_task task-a", cluster.state.register_task("task-a", "peer-a"))
    t.assert_true("task_exists task-a", cluster.state.task_exists("task-a"))

    match cluster.state.get_task("task-a")
        Some(ti: TaskInfo) =>
            t.assert_eq_string("get_task peer_id", ti.peer_id, "peer-a")
            t.assert_true("get_task last_heartbeat_ms sane", ti.last_heartbeat_ms >= 0)
        None => t.assert_true("get_task task-a found", false)

    t.assert_true("heartbeat_task succeeds", cluster.state.heartbeat_task("task-a"))
    t.assert_true("heartbeat_task unknown fails", cluster.state.heartbeat_task("no-such-task") == false)

    t.assert_true("register_task task-b", cluster.state.register_task("task-b", "peer-c"))
    t.assert_eq_int("task_count == 2", cluster.state.task_count(), 2)

    t.assert_true("remove_task task-b", cluster.state.remove_task("task-b"))
    t.assert_eq_int("task_count == 1 after remove", cluster.state.task_count(), 1)
    t.assert_true("task_exists false after remove", cluster.state.task_exists("task-b") == false)

    match cluster.state.get_task("task-b")
        Some(ti: TaskInfo) => t.assert_true("get_task removed unexpectedly Some", false)
        None => t.assert_true("get_task removed correctly None", true)

    t.print_summary("cluster.state (§9 in-memory node structures)")
    return t.failed
