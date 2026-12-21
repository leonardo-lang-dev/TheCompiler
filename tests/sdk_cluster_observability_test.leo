# sdk_cluster_observability_test.leo — cluster.observability's HTTP-ish
# read-only view over §9's structures (docs/distributed-scheduler-architecture.md
# §12). Single-process: cluster.observability.serve_background() runs the
# accept loop on its own detached thread (Stream(T), Phase H's mechanism)
# while this test drives ordinary net.tcp.connect() requests against it
# sequentially — the same "no real concurrency needed for the common
# same-process client+server case" property net.tcp.leo's own
# TcpListener doc comment describes, just with the accept loop itself
# backgrounded instead of interleaved by hand.

module tests.sdk_cluster_observability_test

import cluster.observability
import cluster.state
import net.tcp
import core.strings
import core.bytes
import core.testing

fn recv_all(conn: TcpConnection) -> String
    Array(Byte): result = []
    loop
        Array(Byte): chunk = conn.recv_bytes(65536)
        match chunk.len() == 0
            true => break
            false =>
                result = result.concat(chunk)
    return core.bytes.to_string(result)

fn get(port: Int, path: String) -> String
    match net.tcp.connect("127.0.0.1", port)
        Err(e: NetError) => return ""
        Ok(conn: TcpConnection) =>
            conn.send_bytes(core.bytes.from_string("GET " + path + " HTTP/1.1\r\nHost: localhost\r\n\r\n"))
            String: resp = recv_all(conn)
            conn.close()
            return resp

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Int: port = 58540
    match cluster.observability.bind(port)
        Err(e: ObsError) =>
            t.assert_true("bind(" + (port as String) + ") succeeded: " + e.message, false)
            t.print_summary("cluster.observability (§12 observability layer)")
            return t.failed
        Ok(v: Bool) => ()
    cluster.observability.serve_background()

    # ── /health/live is always 200, regardless of ledger state ──────────
    String: rlive = get(port, "/health/live")
    t.assert_true("/health/live status 200", core.strings.starts_with(rlive, "HTTP/1.1 200"))
    t.assert_true("/health/live body reports alive", core.strings.contains(rlive, "\"alive\":true"))

    # ── /health/ready is false with an empty ledger (no known peers) ────
    String: rready0 = get(port, "/health/ready")
    t.assert_true("/health/ready status 200 (empty)", core.strings.starts_with(rready0, "HTTP/1.1 200"))
    t.assert_true("/health/ready reports false (empty)", core.strings.contains(rready0, "\"ready\":false"))

    # ── /metrics with an empty ledger ────────────────────────────────────
    String: r0 = get(port, "/metrics")
    t.assert_true("/metrics status 200 (empty)", core.strings.starts_with(r0, "HTTP/1.1 200"))
    t.assert_true("/metrics has peer_count field (empty)", core.strings.contains(r0, "\"peer_count\":0"))
    t.assert_true("/metrics has task_count field (empty)", core.strings.contains(r0, "\"task_count\":0"))

    # ── /peers with an empty ledger ──────────────────────────────────────
    String: r1 = get(port, "/peers")
    t.assert_true("/peers status 200 (empty)", core.strings.starts_with(r1, "HTTP/1.1 200"))
    t.assert_true("/peers body is empty array", core.strings.contains(r1, "\r\n\r\n[]"))

    # ── Populate the ledger, then re-check ───────────────────────────────
    t.assert_true("upsert_peer obs-peer-1", cluster.state.upsert_peer("obs-peer-1", "10.0.0.5", 9100, 12, 4))
    t.assert_true("register_task obs-task-1", cluster.state.register_task("obs-task-1", "obs-peer-1"))

    # ── /health/ready flips to true once a peer is known ─────────────────
    String: rready1 = get(port, "/health/ready")
    t.assert_true("/health/ready status 200 (populated)", core.strings.starts_with(rready1, "HTTP/1.1 200"))
    t.assert_true("/health/ready reports true (populated)", core.strings.contains(rready1, "\"ready\":true"))

    String: r2 = get(port, "/metrics")
    t.assert_true("/metrics status 200 (populated)", core.strings.starts_with(r2, "HTTP/1.1 200"))
    t.assert_true("/metrics peer_count == 1", core.strings.contains(r2, "\"peer_count\":1"))
    t.assert_true("/metrics task_count == 1", core.strings.contains(r2, "\"task_count\":1"))

    String: r3 = get(port, "/peers")
    t.assert_true("/peers status 200 (populated)", core.strings.starts_with(r3, "HTTP/1.1 200"))
    t.assert_true("/peers contains obs-peer-1", core.strings.contains(r3, "\"node_id\":\"obs-peer-1\""))
    t.assert_true("/peers contains host", core.strings.contains(r3, "\"host\":\"10.0.0.5\""))
    t.assert_true("/peers contains capacity", core.strings.contains(r3, "\"capacity\":4"))

    String: r4 = get(port, "/tasks")
    t.assert_true("/tasks status 200 (populated)", core.strings.starts_with(r4, "HTTP/1.1 200"))
    t.assert_true("/tasks contains obs-task-1", core.strings.contains(r4, "\"task_id\":\"obs-task-1\""))
    t.assert_true("/tasks contains peer_id", core.strings.contains(r4, "\"peer_id\":\"obs-peer-1\""))

    # ── Unknown route ─────────────────────────────────────────────────────
    String: r5 = get(port, "/does-not-exist")
    t.assert_true("unknown route status 404", core.strings.starts_with(r5, "HTTP/1.1 404"))

    t.print_summary("cluster.observability (§12 observability layer)")
    return t.failed
