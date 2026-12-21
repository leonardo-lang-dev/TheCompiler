# cluster.placement on fixed peer lists (docs/checkpoint-epic-d.md D-D5):
# replicas are the lowest-rtt peers off this node's host and off each
# other's, same-host peers fill in only when no other host has one left,
# and the directory is an HRW ranking of the task id that every node
# computes alike.
module tests.sdk_journal_placement_test

import cluster.placement
import cluster.state
import core.testing

fn peer(id: String, host: String, rtt: Int) -> PeerInfo
    return PeerInfo(node_id: id, host: host, port: 1, rtt_ms: rtt, capacity: 1, last_seen_ms: 0)

fn csv(xs: Array(String)) -> String
    String: out = ""
    Int: i = 0
    loop
        match i >= xs.len()
            true => break
            false => ()
        match i > 0
            true =>
                out = out + ","
            false => ()
        out = out + xs.get(i)
        i = i + 1
    return out

fn reps(peers: Array(PeerInfo)) -> String
    return csv(cluster.placement.replicas("self", "h0", peers, 2))

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # Lowest rtt first; never this node's host; never two on one host.
    Array(PeerInfo): spread = [peer("a", "h0", 1), peer("b", "h1", 9), peer("c", "h1", 2), peer("d", "h2", 5), peer("e", "h3", 7)]
    t.assert_eq_string("two lowest rtt on distinct other hosts", reps(spread), "c,d")
    t.assert_false("distinct hosts are not reported as shared", cluster.placement.shares_host("h0", spread, ["c", "d"]))

    # One other host: one replica there, then the best one left.
    Array(PeerInfo): one_host = [peer("a", "h0", 1), peer("b", "h1", 4), peer("c", "h1", 2)]
    t.assert_eq_string("same host fills in only after the other hosts", reps(one_host), "c,a")
    t.assert_true("a filled-in replica is reported as shared", cluster.placement.shares_host("h0", one_host, ["c", "a"]))

    # Everything on this host (a one-machine cluster).
    Array(PeerInfo): same = [peer("a", "h0", 3), peer("b", "h0", 1), peer("c", "h0", 2)]
    t.assert_eq_string("all on this host: the two lowest rtt", reps(same), "b,c")

    # One peer: one replica. None: nothing. This node is never its own.
    t.assert_eq_string("one peer, one replica", reps([peer("a", "h5", 3)]), "a")
    Array(PeerInfo): nobody = []
    t.assert_eq_string("no peer, no replica", reps(nobody), "")
    t.assert_eq_string("self is skipped", reps([peer("self", "h9", 0), peer("a", "h5", 3)]), "a")

    # The directory: the same ranking from every member's view, with
    # `skip` left out and the others in the same order.
    Array(PeerInfo): from_self = [peer("a", "h1", 1), peer("b", "h2", 1), peer("c", "h3", 1), peer("d", "h4", 1)]
    Array(PeerInfo): from_a = [peer("self", "h0", 1), peer("b", "h2", 1), peer("c", "h3", 1), peer("d", "h4", 1)]
    Array(String): all5 = cluster.placement.hrw_top("n-1-7", "self", from_self, 9, "")
    t.assert_eq_int("at most every member", all5.len(), 5)
    t.assert_eq_string("same ranking from another member", csv(cluster.placement.hrw_top("n-1-7", "a", from_a, 9, "")), csv(all5))
    t.assert_eq_string("top four is a prefix", csv(cluster.placement.hrw_top("n-1-7", "self", from_self, 4, "")), all5.get(0) + "," + all5.get(1) + "," + all5.get(2) + "," + all5.get(3))
    String: first = all5.get(0)
    t.assert_eq_string("skip removes one and keeps the order", csv(cluster.placement.hrw_top("n-1-7", "self", from_self, 4, first)), all5.get(1) + "," + all5.get(2) + "," + all5.get(3) + "," + all5.get(4))
    Bool: differs = csv(cluster.placement.hrw_top("n-1-8", "self", from_self, 5, "")) != csv(all5) or csv(cluster.placement.hrw_top("n-1-9", "self", from_self, 5, "")) != csv(all5)
    t.assert_true("other task ids rank differently", differs)

    t.print_summary("cluster.placement: journal replicas and directory")
    return t.failed
