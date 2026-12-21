# examples/pwa_live_demo/api.leo — the native REST-callable front door
# (driver.rest_gateway, docs/driver-model.md §12) for
# examples.pwa_live_demo.logic.greeting_message(): reachable from any
# external client (curl, a mobile app, another backend service) over
# plain HTTP, no bootstrap module needed — same shape as examples/
# rest_callable_demo/service.leo (see that file's own header comment for
# why `.rest_route(...)` alone is enough: it's compile-time metadata,
# and driver.rest_gateway's activation is entirely runner-orchestrated
# via --enable-rest --rest-port=<port>).
#
# This is a SEPARATE surface from server.leo's own same-origin
# /api/dashboard route, which the browser-facing PWA actually polls —
# two different ports (driver.rest_gateway's --rest-port vs. the PWA's
# own --port), because a browser fetch() across ports is cross-origin,
# and this SDK has no CORS support yet (nothing sets
# Access-Control-Allow-Origin), so a same-origin route is what the PWA
# itself needs. Both doors call the exact same underlying
# logic.greeting_message(), so hot-deploying that one module updates
# what EVERY consumer sees, regardless of which door they came through
# — that's the whole point of this demo, proven end to end by
# runtime/demo_pwa_live_hotdeploy.sh.
#
# `primes`/`sort` below round out the "native REST" story with real
# compute (examples.pwa_live_demo.compute's own plain, unmarked fns —
# same transparent-cluster-dispatch shape as examples/rest_cluster_demo)
# instead of just a static string. Every route here also records a call
# through examples.pwa_live_demo.stats, which both server.leo's own
# /api/dashboard AND a real Prometheus scrape (GET /metrics/prometheus
# on --obs-port, via cluster.custom_metrics) read back from.
module examples.pwa_live_demo.api

import net.rest
import examples.pwa_live_demo.logic
import examples.pwa_live_demo.compute
import examples.pwa_live_demo.stats

callable public fn greeting() -> String
    greeting.rest_route(RestRoute("/api/greeting", "GET", "greeting", false))
    examples.pwa_live_demo.stats.record_greeting()
    return examples.pwa_live_demo.logic.greeting_message()

# GET /api/primes/{range_start}/{range_end} -- count_primes_range is an
# ordinary, unmarked public fn (compute.leo), so the scheduler is free to
# run it locally or ship it to a peer node under real load, exactly like
# examples/rest_cluster_demo's own count_primes.
callable public fn primes(range_start: Int, range_end: Int) -> Result(Int)
    primes.rest_route(RestRoute("/api/primes/{range_start}/{range_end}", "GET", "primes", false))
    match range_end <= range_start
        true => return Err(RestError(net.rest.HTTP_BAD_REQUEST, "range_end must be greater than range_start"))
        false => ()
    match range_end - range_start > 5000000
        true => return Err(RestError(net.rest.HTTP_BAD_REQUEST, "range too large for this demo (max 5,000,000)"))
        false => ()
    examples.pwa_live_demo.stats.record_primes()
    return Ok(examples.pwa_live_demo.compute.count_primes_range(range_start, range_end))

# POST /api/sort  {"numbers":[5,3,1,4,2]}  ->  [1,2,3,4,5]
callable public fn sort(numbers: Array(Int)) -> Array(Int)
    sort.rest_route(RestRoute("/api/sort", "POST", "sort", false))
    examples.pwa_live_demo.stats.record_sort()
    return examples.pwa_live_demo.compute.quicksort_ints(numbers)
