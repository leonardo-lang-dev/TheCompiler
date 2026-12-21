# examples/pwa_live_demo/stats.leo — request counters, read two ways:
# a friendly JSON summary in server.leo's own /api/dashboard (for the
# browser), and real Prometheus counters merged into cluster.
# observability's GET /metrics/prometheus (for anything that scrapes a
# --obs-port, e.g. Kubernetes/Prometheus/KEDA) via cluster.
# custom_metrics.begin_polling — see that module's own header comment
# for the full design (a real per-instance vtable dispatch through
# Array(CustomMetric), not a closure registry).
module examples.pwa_live_demo.stats

import cluster.custom_metrics

static Int: g_greeting_calls = 0
static Int: g_primes_calls = 0
static Int: g_sort_calls = 0

public fn record_greeting() -> ()
    g_greeting_calls = g_greeting_calls + 1
    return ()

public fn record_primes() -> ()
    g_primes_calls = g_primes_calls + 1
    return ()

public fn record_sort() -> ()
    g_sort_calls = g_sort_calls + 1
    return ()

public fn greeting_calls() -> Int
    return g_greeting_calls

public fn primes_calls() -> Int
    return g_primes_calls

public fn sort_calls() -> Int
    return g_sort_calls

# Three distinct metric names, not one name with a label -- CustomMetric's
# own render_one() (cluster/custom_metrics.leo) emits a bare "name value"
# sample with no label support, so three counters sharing one name would
# render three colliding "# TYPE"/sample blocks, which Prometheus text-
# exposition format forbids.
public interface GreetingRequests
    Int: count

    fn name() -> String
        return "leonardo_pwa_greeting_requests_total"

    fn help() -> String
        return "Total requests served by examples.pwa_live_demo's /api/greeting"

    fn metric_type() -> String
        return "counter"

    fn value() -> Float
        return count as Float

public interface PrimesRequests
    Int: count

    fn name() -> String
        return "leonardo_pwa_primes_requests_total"

    fn help() -> String
        return "Total requests served by examples.pwa_live_demo's /api/primes"

    fn metric_type() -> String
        return "counter"

    fn value() -> Float
        return count as Float

public interface SortRequests
    Int: count

    fn name() -> String
        return "leonardo_pwa_sort_requests_total"

    fn help() -> String
        return "Total requests served by examples.pwa_live_demo's /api/sort"

    fn metric_type() -> String
        return "counter"

    fn value() -> Float
        return count as Float

public sync fn poll_metrics() -> Array(CustomMetric)
    Array(CustomMetric): batch = []
    batch.append(GreetingRequests(count: g_greeting_calls))
    batch.append(PrimesRequests(count: g_primes_calls))
    batch.append(SortRequests(count: g_sort_calls))
    return batch
