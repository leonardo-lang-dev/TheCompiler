# sdk_metrics_prometheus_test.leo — GET /metrics/prometheus
# (docs/driver-model.md §8, docs/k8s-autoscaling-metrics-design.md):
# cluster.observability's new Prometheus-text-exposition endpoint, backed
# by the default driver.metrics module (runtime/default-driver-src/
# metrics.leo) that `leonardo-c run` loads automatically (docs/driver-
# model.md §3.1 — a global driver always loads, the default unless
# overridden). Mirrors sdk_cluster_observability_test.leo's own
# bind/serve_background/net.tcp-client structure exactly — same
# single-process "no real concurrency needed" pattern, just pointed at
# the new route instead of the existing JSON ones. Confirms the existing
# GET /metrics (JSON) is completely unaffected — this is additive
# surface, not a replacement.

module tests.sdk_metrics_prometheus_test

import cluster.observability
import cluster.state
import cluster.custom_metrics
import net.tcp
import core.strings
import core.bytes
import core.testing
import os.time

# A minimal, real CustomMetric implementation for the merge test below —
# structurally conforms to cluster.custom_metrics.CustomMetric (imported
# unqualified per Leonardo's structural-conformance rules) purely by
# having the right method set, no explicit "implements" declaration.
interface WidgetsShipped
    Int: count

    fn name() -> String
        return "widgets_shipped"

    fn help() -> String
        return "Total widgets shipped by this test"

    fn metric_type() -> String
        return "counter"

    fn value() -> Float
        return count as Float

fn app_custom_metrics() -> Array(CustomMetric)
    Array(CustomMetric): batch = []
    batch.append(WidgetsShipped(count: 9))
    return batch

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

    Int: port = 58541
    match cluster.observability.bind(port)
        Err(e: ObsError) =>
            t.assert_true("bind(" + (port as String) + ") succeeded: " + e.message, false)
            t.print_summary("driver.metrics / GET /metrics/prometheus")
            return t.failed
        Ok(v: Bool) => ()
    cluster.observability.serve_background()

    # ── Empty ledger: status, content-type, and every v1 gauge present ───
    String: r0 = get(port, "/metrics/prometheus")
    t.assert_true("/metrics/prometheus status 200 (empty)", core.strings.starts_with(r0, "HTTP/1.1 200"))
    t.assert_true("/metrics/prometheus content-type is text/plain (not JSON)", core.strings.contains(r0, "Content-Type: text/plain; version=0.0.4"))
    t.assert_true("HELP line for leonardo_peer_count present", core.strings.contains(r0, "# HELP leonardo_peer_count"))
    t.assert_true("TYPE line for leonardo_peer_count is gauge", core.strings.contains(r0, "# TYPE leonardo_peer_count gauge"))
    t.assert_true("leonardo_peer_count sample == 0 (empty ledger)", core.strings.contains(r0, "leonardo_peer_count 0"))
    t.assert_true("leonardo_token_count sample == 0 (empty ledger)", core.strings.contains(r0, "leonardo_token_count 0"))
    t.assert_true("leonardo_task_count sample == 0 (empty ledger)", core.strings.contains(r0, "leonardo_task_count 0"))
    t.assert_true("leonardo_capacity_available_slots HELP present", core.strings.contains(r0, "# HELP leonardo_capacity_available_slots"))
    t.assert_true("leonardo_capacity_available_slots TYPE is gauge", core.strings.contains(r0, "# TYPE leonardo_capacity_available_slots gauge"))

    # ── Populate the ledger, then re-check the same two counters
    # /metrics (JSON) already covers (sdk_cluster_observability_test.leo)
    # — this is the SAME underlying cluster.state data, just re-rendered,
    # so it must track it exactly. ──────────────────────────────────────
    t.assert_true("upsert_peer prom-peer-1", cluster.state.upsert_peer("prom-peer-1", "10.0.0.9", 9100, 7, 3))
    t.assert_true("register_task prom-task-1", cluster.state.register_task("prom-task-1", "prom-peer-1"))

    String: r1 = get(port, "/metrics/prometheus")
    t.assert_true("/metrics/prometheus status 200 (populated)", core.strings.starts_with(r1, "HTTP/1.1 200"))
    t.assert_true("leonardo_peer_count sample == 1 (populated)", core.strings.contains(r1, "leonardo_peer_count 1"))
    t.assert_true("leonardo_task_count sample == 1 (populated)", core.strings.contains(r1, "leonardo_task_count 1"))

    # ── cluster.custom_metrics: an app's own metrics merged into the SAME
    # /metrics/prometheus response, alongside driver.metrics' built-in
    # gauges — cluster.observability.prometheus_metrics_response()'s own
    # merge logic (its header comment has the full design). Real
    # cross-module trait usage: WidgetsShipped (this module) structurally
    # conforms to CustomMetric (cluster.custom_metrics) and is boxed into
    # a real trait object crossing a real Stream(Array(CustomMetric)) —
    # the exact combination that surfaced three separate compiler bugs
    # while this feature was being built (docs/status.md has the full
    # writeup): real dynamic dispatch for Array(Trait), the trait's own
    # `.__clone` corrupting a boxed value on the stream-crossing clone,
    # and a missing Expr::StreamOp arm breaking cross-stream Cursor(T)
    # capture. ────────────────────────────────────────────────────────────
    cluster.custom_metrics.begin_polling(app_custom_metrics, 50)
    os.time.sleep_millis(300)

    String: r2 = get(port, "/metrics/prometheus")
    t.assert_true("/metrics/prometheus status 200 (custom metrics merged in)", core.strings.starts_with(r2, "HTTP/1.1 200"))
    t.assert_true("driver.metrics gauges still present alongside custom metrics", core.strings.contains(r2, "leonardo_peer_count 1"))
    t.assert_true("HELP line for the app's own custom metric present", core.strings.contains(r2, "# HELP widgets_shipped Total widgets shipped by this test"))
    t.assert_true("TYPE line for the app's own custom metric is counter", core.strings.contains(r2, "# TYPE widgets_shipped counter"))
    t.assert_true("sample value for the app's own custom metric is correct", core.strings.contains(r2, "widgets_shipped 9"))

    # ── Existing GET /metrics (JSON) is untouched by any of this ─────────
    String: rjson = get(port, "/metrics")
    t.assert_true("/metrics (JSON) still 200", core.strings.starts_with(rjson, "HTTP/1.1 200"))
    t.assert_true("/metrics (JSON) content-type still application/json", core.strings.contains(rjson, "Content-Type: application/json"))
    t.assert_true("/metrics (JSON) peer_count == 1", core.strings.contains(rjson, "\"peer_count\":1"))
    t.assert_true("/metrics (JSON) body has no Prometheus HELP lines", core.strings.contains(rjson, "# HELP") == false)

    t.print_summary("driver.metrics / GET /metrics/prometheus")
    return t.failed
