# sdk_cluster_gossip_test.leo — cluster.gossip's Leonardo-facing API
# (docs/distributed-scheduler-architecture.md §6). Single-process, no real
# peer to gossip with (same "single-process, no network" precedent as
# tests/sdk_cluster_scheduler_test.leo) — the real network round trip is
# covered by runtime/rpc_smoke_test.sh, which now exercises a genuine
# cluster.gossip.run_one_round() between two live processes.

module tests.sdk_cluster_gossip_test

import cluster.gossip
import cluster.state
import cluster.rpc
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    cluster.gossip.configure("gossip-test-node", 1, 1, "/no/such/ca.pem", "/no/such/cert.pem", "/no/such/key.pem", 50000, "leo-test-cluster", "", 0, "", 0, "", "")

    # ── Empty ledger: no known peers → zero rounds, no crash ───────────────
    Array(GossipRound): empty_result = cluster.gossip.run_one_round()
    t.assert_eq_int("run_one_round with empty ledger returns []", empty_result.len(), 0)

    # ── A peer nobody's listening for → exchange fails cleanly ─────────────
    # Bogus TLS fixture paths above already guarantee leo_tls_connect can't
    # even complete a handshake, independent of whether anything is
    # listening on the port — exercises gossip_with's Err(RpcError) branch
    # without needing real certs or a second process.
    t.assert_true("upsert_peer bogus-node", cluster.state.upsert_peer("bogus-node", "127.0.0.1", 1, 0, 0))
    Array(GossipRound): fail_result = cluster.gossip.run_one_round()
    t.assert_eq_int("run_one_round against unreachable peer returns 1 round", fail_result.len(), 1)
    match fail_result.len() == 1
        true =>
            GossipRound: r = fail_result.get(0)
            t.assert_eq_string("failed round peer_id", r.peer_id, "bogus-node")
            t.assert_true("failed round ok == false", r.ok == false)
        false => ()

    # ── Cluster-wide peer-topology propagation (DRIVER_MSG_ROUTE_PEER_GOSSIP) ──
    # PeerAnnounce serialize/deserialize round-trip (Array(PeerDescriptor) as
    # a direct wire field — same shape already proven by cluster.network's
    # ConfigSnapshot/admin CLI's AdminListResponse). PeerDescriptor lives in
    # cluster.rpc, not cluster.gossip — deliberately NOT PeerInfo-shaped, see
    # cluster.rpc.leo's PeerDescriptor/PeerAnnounce doc comment.
    Array(PeerDescriptor): announce_peers_in = [
        PeerDescriptor(node_id: "announce-peer-1", host: "10.1.1.1", port: 100, capacity: 2),
        PeerDescriptor(node_id: "announce-peer-2", host: "10.1.1.2", port: 200, capacity: 3)
    ]
    PeerAnnounce: announce_out = PeerAnnounce(peers: announce_peers_in)
    PeerAnnounce: announce_roundtrip = PeerAnnounce.deserialize(announce_out.serialize())
    t.assert_eq_int("PeerAnnounce round-trip peer count", announce_roundtrip.peers.len(), 2)
    t.assert_eq_string("PeerAnnounce round-trip peer 0 node_id", announce_roundtrip.peers.get(0).node_id, "announce-peer-1")
    t.assert_eq_int("PeerAnnounce round-trip peer 1 port", announce_roundtrip.peers.get(1).port, 200)

    # on_peer_announce (server side of DRIVER_MSG_ROUTE_PEER_GOSSIP, routed
    # here by cluster.scheduler.on_driver_msg) actually merges into
    # cluster.state — not just a deserialize smoke check.
    t.assert_true("announce-peer-1 not yet known", cluster.state.peer_exists("announce-peer-1") == false)
    Array(Byte): ignored_ack = cluster.gossip.on_peer_announce(announce_out.serialize())
    t.assert_true("on_peer_announce merges announce-peer-1", cluster.state.peer_exists("announce-peer-1"))
    t.assert_true("on_peer_announce merges announce-peer-2", cluster.state.peer_exists("announce-peer-2"))

    # ── configure()/start() smoke check: the ticker stream itself
    # compiles and runs without crashing. The substantive ticker
    # validation (a real background-thread gossip round updating the
    # ledger) is runtime/rpc_smoke_test.sh's job — a single-process test
    # has no second listening peer for the ticker to actually exchange
    # with. ────────────────────────────────────────────────────────────────
    cluster.gossip.start_ticker()
    t.assert_true("start_ticker() did not crash", true)

    t.print_summary("cluster.gossip (§6 gossip/telemetry protocol)")
    return t.failed
