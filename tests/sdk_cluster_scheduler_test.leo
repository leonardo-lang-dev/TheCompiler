# sdk_cluster_scheduler_test.leo — cluster.scheduler's §10 placement
# decision + the real cluster.rpc handler functions, exercised
# single-process (no network — the real two-process round trip is
# runtime/rpc_smoke_test.sh, which now uses these same handlers for
# real). See docs/distributed-scheduler-architecture.md §10.
#
# choose_placement's local-capacity branch depends on the real host's
# live CPU/RAM (via §8's capacity engine) — tests that need to force the
# "local insufficient, must look at peers" branch deterministically
# configure() with deliberately huge weights (core_weight/mem_weight_mb
# far larger than any real host's free cores/RAM), guaranteeing
# available_slots == 0 regardless of the actual host. Tests that need
# the "local sufficient" branch ask for 0 slots instead — capacity is
# never negative, so 0 is always satisfiable without depending on real
# host state either way.

module tests.sdk_cluster_scheduler_test

import cluster.scheduler
import cluster.state
import cluster.rpc
import core.testing
import core.strings

# §17 v1 canonical remote-task handler (fn(Array(Byte)) -> Array(Byte)),
# resolved by qualified name through the Symbol Table in the on_dispatch
# execution tests below. Returns the byte-sum of the payload as a
# single-byte array.
public fn sum_bytes(payload: Array(Byte)) -> Array(Byte)
    Int: total = 0
    Int: i = 0
    Int: n = payload.len()
    loop
        match i >= n
            true => break
            false => ()
        total = total + (payload.get(i) as Int)
        i = i + 1
    Array(Byte): out = []
    out.append(total as Byte)
    return out

# Public but NOT the canonical shape — on_dispatch must refuse to execute
# it (signature mismatch), proving the Symbol Table signature validation
# actually gates the call.
public fn not_canonical(x: Int) -> Int
    return x + 1

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── choose_placement: local sufficient (0 slots always satisfiable) ────
    cluster.scheduler.configure("node-x", "test-cluster", 1, 1, "", "", "", "", "")
    match cluster.scheduler.choose_placement(0)
        None => t.assert_true("0 slots needed stays local", true)
        Some(peer_id: String) => t.assert_true("0 slots needed unexpectedly routed to " + peer_id, false)

    # ── choose_placement: local insufficient, no qualifying peer → local ───
    cluster.scheduler.configure("node-x", "test-cluster", 1000000, 1000000, "", "", "", "", "")
    match cluster.scheduler.choose_placement(1)
        None => t.assert_true("no qualifying peer degrades to local", true)
        Some(peer_id: String) => t.assert_true("unexpectedly routed to " + peer_id + " with no qualifying peer", false)

    # ── choose_placement: local insufficient, one qualifying peer ──────────
    t.assert_true("upsert peer-a", cluster.state.upsert_peer("peer-a", "10.0.0.1", 9000, 20, 8))
    match cluster.scheduler.choose_placement(1)
        None => t.assert_true("qualifying peer found", false)
        Some(peer_id: String) => t.assert_eq_string("routed to the only qualifying peer", peer_id, "peer-a")

    # ── choose_placement: multiple qualifying peers, lowest rtt wins ───────
    t.assert_true("upsert peer-b (lower rtt)", cluster.state.upsert_peer("peer-b", "10.0.0.2", 9001, 5, 8))
    t.assert_true("upsert peer-c (higher rtt)", cluster.state.upsert_peer("peer-c", "10.0.0.3", 9002, 50, 8))
    match cluster.scheduler.choose_placement(1)
        None => t.assert_true("qualifying peer found among three", false)
        Some(peer_id: String) => t.assert_eq_string("lowest-rtt peer wins", peer_id, "peer-b")

    # ── choose_placement: peers with insufficient capacity are skipped ─────
    t.assert_true("upsert peer-d (lowest rtt but too little capacity)", cluster.state.upsert_peer("peer-d", "10.0.0.4", 9003, 1, 0))
    match cluster.scheduler.choose_placement(1)
        None => t.assert_true("qualifying peer found ignoring low-capacity peer-d", false)
        Some(peer_id: String) => t.assert_eq_string("low-capacity peer-d correctly skipped", peer_id, "peer-b")

    # reset to small weights for the handler-function tests below, so
    # on_slot's own capacity check behaves like a real, mostly-idle node.
    cluster.scheduler.configure("server-node", "test-cluster", 1, 1, "", "", "", "", "")

    # ── on_join ──────────────────────────────────────────────────────────
    JoinRequest: good_join = JoinRequest(cluster_name: "test-cluster", node_id: "joiner-a", host: "10.0.0.9", port: 9100, driver_sig: "", app_sig: "", lease_settings: cluster.rpc.lease_settings(), ai: "")
    PeerExchange: good_pex = cluster.scheduler.on_join(good_join)
    t.assert_true("on_join accepts matching cluster_name", good_pex.accepted)
    t.assert_true("on_join registers the peer", cluster.state.peer_exists("joiner-a"))

    JoinRequest: bad_join = JoinRequest(cluster_name: "wrong-cluster", node_id: "joiner-b", host: "10.0.0.10", port: 9101, driver_sig: "", app_sig: "", lease_settings: cluster.rpc.lease_settings(), ai: "")
    PeerExchange: bad_pex = cluster.scheduler.on_join(bad_join)
    t.assert_true("on_join rejects mismatched cluster_name", bad_pex.accepted == false)
    t.assert_true("on_join does not register a rejected peer", cluster.state.peer_exists("joiner-b") == false)

    # Lease settings must agree cluster-wide (docs/checkpoint-epic-e.md E-D8).
    JoinRequest: lease_join = JoinRequest(cluster_name: "test-cluster", node_id: "joiner-c", host: "10.0.0.11", port: 9102, driver_sig: "", app_sig: "", lease_settings: "renew_ms=1000;lease_ms=9000;drift_pct=10;cutoff_pct=20", ai: "")
    PeerExchange: lease_pex = cluster.scheduler.on_join(lease_join)
    t.assert_true("on_join rejects different lease settings", lease_pex.accepted == false)
    t.assert_true("the reason names the lease settings", core.strings.contains(lease_pex.reason, "lease settings mismatch"))
    t.assert_true("on_join does not register the peer with other lease settings", cluster.state.peer_exists("joiner-c") == false)

    # ── on_slot ──────────────────────────────────────────────────────────
    # 0 slots, as this file's header says for the "local sufficient" branch:
    # asking for 1 needed a free core on the real host, and with every core
    # busy (another build on the machine) the request was refused and this
    # check and the dispatch, heartbeat and revoke checks that use its token
    # failed (reproduced by saturating the CPU; docs/status.md). The refusal
    # itself is checked below with weights no host can meet.
    SlotRequest: slot_req = SlotRequest(node_id: "joiner-a", n: 0)
    Token: slot_tok = cluster.scheduler.on_slot(slot_req)
    t.assert_true("on_slot issues a real token when capacity allows", slot_tok.token_id != "")
    t.assert_true("issued token is valid", cluster.state.token_valid(slot_tok.token_id))
    t.assert_eq_int("issued token slots matches request", slot_tok.slots, 0)

    cluster.scheduler.configure("server-node", "test-cluster", 1000000, 1000000, "", "", "", "", "")
    SlotRequest: slot_req_over = SlotRequest(node_id: "joiner-a", n: 1)
    Token: slot_tok_rejected = cluster.scheduler.on_slot(slot_req_over)
    t.assert_true("on_slot rejects when capacity is exhausted", slot_tok_rejected.token_id == "")
    cluster.scheduler.configure("server-node", "test-cluster", 1, 1, "", "", "", "", "")

    # ── on_dispatch ──────────────────────────────────────────────────────
    TaskResult: dispatch_bad = cluster.scheduler.on_dispatch(DispatchRequest(token_id: "no-such-token", task_id: "task-x", fn_name: "", payload: [1 as Byte]))
    t.assert_true("on_dispatch rejects an invalid token", dispatch_bad.ok == false)

    TaskResult: dispatch_good = cluster.scheduler.on_dispatch(DispatchRequest(token_id: slot_tok.token_id, task_id: "task-y", fn_name: "", payload: [1 as Byte]))
    t.assert_true("on_dispatch accepts a valid token", dispatch_good.ok)
    t.assert_true("ledger-only dispatch returns an empty result", dispatch_good.result.len() == 0)
    t.assert_true("on_dispatch registers the task", cluster.state.task_exists("task-y"))
    t.assert_true("on_dispatch does NOT auto-revoke the token (revocation is a separate, explicit operation)", cluster.state.token_valid(slot_tok.token_id))

    # ── on_dispatch: §17 v1 remote execution (single-process — the
    # Symbol Table resolves THIS module's own canonical handler, the
    # exact same leo_task_invoke path a remote dispatch takes) ────────────
    TaskResult: exec_good = cluster.scheduler.on_dispatch(DispatchRequest(token_id: slot_tok.token_id, task_id: "task-exec-1", fn_name: "tests.sdk_cluster_scheduler_test.sum_bytes", payload: [10 as Byte, 20 as Byte, 12 as Byte]))
    t.assert_true("on_dispatch executes a canonical handler", exec_good.ok)
    t.assert_true("executed handler's result comes back", exec_good.result.len() == 1 and exec_good.result.get(0) == 42)
    t.assert_true("executed dispatch registers its task too", cluster.state.task_exists("task-exec-1"))

    TaskResult: exec_unknown = cluster.scheduler.on_dispatch(DispatchRequest(token_id: slot_tok.token_id, task_id: "task-exec-2", fn_name: "tests.sdk_cluster_scheduler_test.no_such_fn", payload: [1 as Byte]))
    t.assert_true("on_dispatch rejects an unknown fn_name", exec_unknown.ok == false)

    TaskResult: exec_badsig = cluster.scheduler.on_dispatch(DispatchRequest(token_id: slot_tok.token_id, task_id: "task-exec-3", fn_name: "tests.sdk_cluster_scheduler_test.not_canonical", payload: [1 as Byte]))
    t.assert_true("on_dispatch rejects a public fn with a non-canonical signature", exec_badsig.ok == false)

    # ── on_heartbeat ─────────────────────────────────────────────────────
    Ack: hb_good = cluster.scheduler.on_heartbeat(HeartbeatRequest(task_id: "task-y"))
    t.assert_true("on_heartbeat succeeds for a registered task", hb_good.ok)
    Ack: hb_bad = cluster.scheduler.on_heartbeat(HeartbeatRequest(task_id: "no-such-task"))
    t.assert_true("on_heartbeat fails for an unknown task", hb_bad.ok == false)

    # ── on_revoke ────────────────────────────────────────────────────────
    # 0 slots for the same reason as on_slot's check above.
    SlotRequest: slot_req2 = SlotRequest(node_id: "joiner-a", n: 0)
    Token: tok_to_revoke = cluster.scheduler.on_slot(slot_req2)
    Ack: revoke_good = cluster.scheduler.on_revoke(RevokeRequest(token_id: tok_to_revoke.token_id))
    t.assert_true("on_revoke succeeds for a live token", revoke_good.ok)
    t.assert_true("on_revoke token now invalid", cluster.state.token_valid(tok_to_revoke.token_id) == false)
    Ack: revoke_bad = cluster.scheduler.on_revoke(RevokeRequest(token_id: "no-such-token"))
    t.assert_true("on_revoke fails for an unknown token", revoke_bad.ok == false)

    # ── on_leave ─────────────────────────────────────────────────────────
    Ack: leave_ack = cluster.scheduler.on_leave(LeaveNotice(node_id: "joiner-a"))
    t.assert_true("on_leave always acks", leave_ack.ok)
    t.assert_true("on_leave removes the peer", cluster.state.peer_exists("joiner-a") == false)

    t.print_summary("cluster.scheduler (§10 placement decision)")
    return t.failed
