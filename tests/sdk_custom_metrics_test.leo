# sdk_custom_metrics_test.leo — cluster.custom_metrics: developer-defined
# Prometheus metrics on top of driver.metrics' built-in gauges. See
# sdk/cluster/custom_metrics.leo's own header for the full design history
# (why a "register a closure" API and a plain "build the array yourself"
# API were both tried and superseded) and docs/ownership.md §9c /
# docs/status.md for the three compiler bugs found and fixed building
# this feature end to end (real dynamic dispatch for Array(Trait), the
# trait's own `.__clone` corrupting a boxed value crossing a stream, and
# a missing capture arm for `Cursor(T)` reads). This file exercises the
# module directly; tests/sdk_metrics_prometheus_test.leo covers the
# cluster.observability HTTP-route merge.

module tests.sdk_custom_metrics_test

import cluster.custom_metrics
import core.strings
import os.time
import core.testing

interface OrdersProcessed
    Int: count

    fn name() -> String
        return "orders_processed"

    fn help() -> String
        return "Total orders processed"

    fn metric_type() -> String
        return "counter"

    fn value() -> Float
        return count as Float

interface QueueDepth
    Int: depth

    fn name() -> String
        return "queue_depth"

    fn help() -> String
        return "Current queue depth"

    fn metric_type() -> String
        return "gauge"

    fn value() -> Float
        return depth as Float

sync fn two_metrics() -> Array(CustomMetric)
    Array(CustomMetric): batch = []
    batch.append(OrdersProcessed(count: 42))
    batch.append(QueueDepth(depth: 7))
    return batch

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── render()/render_one(): direct call, no streaming involved ────────
    String: direct = cluster.custom_metrics.render(two_metrics())
    t.assert_true("render() HELP line for orders_processed", core.strings.contains(direct, "# HELP orders_processed Total orders processed"))
    t.assert_true("render() TYPE line for orders_processed is counter", core.strings.contains(direct, "# TYPE orders_processed counter"))
    t.assert_true("render() sample value for orders_processed", core.strings.contains(direct, "orders_processed 42"))
    t.assert_true("render() HELP line for queue_depth", core.strings.contains(direct, "# HELP queue_depth Current queue depth"))
    t.assert_true("render() TYPE line for queue_depth is gauge", core.strings.contains(direct, "# TYPE queue_depth gauge"))
    t.assert_true("render() sample value for queue_depth", core.strings.contains(direct, "queue_depth 7"))

    # ── render_cached() before begin_polling: "" (never a crash) ─────────
    t.assert_eq_string("render_cached() is empty before begin_polling is ever called", cluster.custom_metrics.render_cached(), "")

    # ── begin_polling() + render_cached(): the real background-stream path.
    # Cross-module: CustomMetric is declared in cluster.custom_metrics,
    # OrdersProcessed/QueueDepth here — the exact shape that surfaced the
    # "private interface silently not registered cross-module" pitfall
    # during development (CustomMetric must be `public interface`, or the
    # importing module never sees it as a trait at all). ──────────────────
    cluster.custom_metrics.begin_polling(two_metrics, 50)
    os.time.sleep_millis(300)

    String: cached = cluster.custom_metrics.render_cached()
    t.assert_true("render_cached() populated after begin_polling", cached != "")
    t.assert_true("render_cached() contains orders_processed", core.strings.contains(cached, "orders_processed 42"))
    t.assert_true("render_cached() contains queue_depth", core.strings.contains(cached, "queue_depth 7"))

    t.print_summary("cluster.custom_metrics (developer-defined Prometheus metrics)")
    return t.failed
