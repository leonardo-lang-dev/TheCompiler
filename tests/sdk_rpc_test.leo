# sdk_rpc_test.leo — cluster.rpc type-layer coverage: serialize/deserialize
# round-trip for every wire body type, without opening any sockets. The
# real end-to-end mTLS round-trip (all 6 operations against a live server)
# is tests/rpc_smoke_client.leo + tests/rpc_smoke_server.leo, driven by
# runtime/rpc_smoke_test.sh — needs two concurrent OS processes, so it
# can't live in this single-process sdk_* suite. See
# tests/sdk_protocol_test.leo for cluster.protocol's own header-framing
# coverage (not repeated in full here).

module tests.sdk_rpc_test

import cluster.rpc
import cluster.protocol
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── JoinRequest / PeerExchange ────────────────────────────────────────
    JoinRequest: jreq = JoinRequest(cluster_name: "leo-test-cluster", node_id: "node-A", host: "10.0.0.5", port: 9000, driver_sig: "deadbeef", app_sig: "cafef00d", lease_settings: "renew_ms=1000;lease_ms=5000;drift_pct=10;cutoff_pct=20", ai: "")
    JoinRequest: jreq2 = JoinRequest.deserialize(jreq.serialize())
    t.assert_eq_string("JoinRequest.cluster_name round-trip", jreq2.cluster_name, "leo-test-cluster")
    t.assert_eq_string("JoinRequest.node_id round-trip", jreq2.node_id, "node-A")
    t.assert_eq_string("JoinRequest.host round-trip", jreq2.host, "10.0.0.5")
    t.assert_eq_int("JoinRequest.port round-trip", jreq2.port, 9000)
    t.assert_eq_string("JoinRequest.driver_sig round-trip", jreq2.driver_sig, "deadbeef")
    t.assert_eq_string("JoinRequest.app_sig round-trip", jreq2.app_sig, "cafef00d")
    t.assert_eq_string("JoinRequest.lease_settings round-trip", jreq2.lease_settings, "renew_ms=1000;lease_ms=5000;drift_pct=10;cutoff_pct=20")

    PeerExchange: pex = PeerExchange(accepted: true, node_id: "node-B", cluster_name: "leo-test-cluster", reason: "", network_snapshot: [(1 as Byte), (2 as Byte), (3 as Byte)], ai: "")
    PeerExchange: pex2 = PeerExchange.deserialize(pex.serialize())
    t.assert_eq_bool("PeerExchange.accepted round-trip", pex2.accepted, true)
    t.assert_eq_string("PeerExchange.node_id round-trip", pex2.node_id, "node-B")
    t.assert_eq_string("PeerExchange.reason round-trip (empty)", pex2.reason, "")
    t.assert_eq_int("PeerExchange.network_snapshot round-trip (len)", pex2.network_snapshot.len(), 3)

    PeerExchange: pex_rej = PeerExchange(accepted: false, node_id: "node-B", cluster_name: "leo-test-cluster", reason: "wrong cluster name", network_snapshot: [], ai: "")
    PeerExchange: pex_rej2 = PeerExchange.deserialize(pex_rej.serialize())
    t.assert_eq_bool("PeerExchange.accepted round-trip (false)", pex_rej2.accepted, false)
    t.assert_eq_string("PeerExchange.reason round-trip", pex_rej2.reason, "wrong cluster name")
    t.assert_eq_int("PeerExchange.network_snapshot round-trip (empty)", pex_rej2.network_snapshot.len(), 0)

    # ── SlotRequest / Token ───────────────────────────────────────────────
    SlotRequest: sreq = SlotRequest(node_id: "node-A", n: 4)
    SlotRequest: sreq2 = SlotRequest.deserialize(sreq.serialize())
    t.assert_eq_string("SlotRequest.node_id round-trip", sreq2.node_id, "node-A")
    t.assert_eq_int("SlotRequest.n round-trip", sreq2.n, 4)

    Token: tok = Token(token_id: "11111111-1111-4111-8111-111111111111", peer_id: "node-B", slots: 4, ttl_ms: 30000)
    Token: tok2 = Token.deserialize(tok.serialize())
    t.assert_eq_string("Token.token_id round-trip", tok2.token_id, "11111111-1111-4111-8111-111111111111")
    t.assert_eq_string("Token.peer_id round-trip", tok2.peer_id, "node-B")
    t.assert_eq_int("Token.slots round-trip", tok2.slots, 4)
    t.assert_eq_int("Token.ttl_ms round-trip", tok2.ttl_ms, 30000)

    # ── DispatchRequest / Ack ─────────────────────────────────────────────
    DispatchRequest: dreq = DispatchRequest(token_id: "11111111-1111-4111-8111-111111111111", task_id: "task-42", fn_name: "some.module.handler", payload: [222, 173, 190, 239])
    DispatchRequest: dreq2 = DispatchRequest.deserialize(dreq.serialize())
    t.assert_eq_string("DispatchRequest.token_id round-trip", dreq2.token_id, "11111111-1111-4111-8111-111111111111")
    t.assert_eq_string("DispatchRequest.task_id round-trip", dreq2.task_id, "task-42")
    t.assert_eq_string("DispatchRequest.fn_name round-trip", dreq2.fn_name, "some.module.handler")
    t.assert_eq_int("DispatchRequest.payload.len() round-trip", dreq2.payload.len(), 4)
    t.assert_true("DispatchRequest.payload bytes round-trip", dreq2.payload.get(0) == 222 and dreq2.payload.get(1) == 173 and dreq2.payload.get(2) == 190 and dreq2.payload.get(3) == 239)

    Ack: ack = Ack(ok: true, reason: "")
    Ack: ack2 = Ack.deserialize(ack.serialize())
    t.assert_eq_bool("Ack.ok round-trip", ack2.ok, true)

    TaskResult: tr = TaskResult(ok: true, reason: "", result: [4, 8, 15], code: 0)
    TaskResult: tr2 = TaskResult.deserialize(tr.serialize())
    t.assert_eq_bool("TaskResult.ok round-trip", tr2.ok, true)
    t.assert_eq_int("TaskResult.result.len() round-trip", tr2.result.len(), 3)
    t.assert_true("TaskResult.result bytes round-trip", tr2.result.get(0) == 4 and tr2.result.get(1) == 8 and tr2.result.get(2) == 15)

    Ack: ack_fail = Ack(ok: false, reason: "token expired")
    Ack: ack_fail2 = Ack.deserialize(ack_fail.serialize())
    t.assert_eq_bool("Ack.ok round-trip (false)", ack_fail2.ok, false)
    t.assert_eq_string("Ack.reason round-trip", ack_fail2.reason, "token expired")

    # ── HeartbeatRequest / RevokeRequest / LeaveNotice ────────────────────
    HeartbeatRequest: hreq = HeartbeatRequest(task_id: "task-42")
    HeartbeatRequest: hreq2 = HeartbeatRequest.deserialize(hreq.serialize())
    t.assert_eq_string("HeartbeatRequest.task_id round-trip", hreq2.task_id, "task-42")

    RevokeRequest: rreq = RevokeRequest(token_id: "11111111-1111-4111-8111-111111111111")
    RevokeRequest: rreq2 = RevokeRequest.deserialize(rreq.serialize())
    t.assert_eq_string("RevokeRequest.token_id round-trip", rreq2.token_id, "11111111-1111-4111-8111-111111111111")

    LeaveNotice: lnot = LeaveNotice(node_id: "node-A")
    LeaveNotice: lnot2 = LeaveNotice.deserialize(lnot.serialize())
    t.assert_eq_string("LeaveNotice.node_id round-trip", lnot2.node_id, "node-A")

    # ── Header framing sanity (full coverage in sdk_protocol_test.leo) ────
    RequestHeader: rh = RequestHeader(caller_id: [0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte, 0 as Byte], op_code: cluster.protocol.OP_JOIN, body_length: jreq.serialize().len())
    t.assert_eq_int("RequestHeader packed size == 22", cluster.protocol.pack_request_header(rh).len(), 22)

    t.print_summary("cluster.rpc (type layer)")
    return t.failed
