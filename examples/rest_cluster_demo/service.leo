# examples/rest_cluster_demo/service.leo — the two newest, biggest
# pieces of work this project has (task #238-260's `driver.rest_gateway`
# and the pre-existing `driver.cluster` transparent gateway, docs/
# distributed-scheduler-architecture.md §14) combined into one demo: a
# REST endpoint reachable with plain `curl` whose actual computation may
# genuinely run on a DIFFERENT physical node than the one that answers
# the HTTP request — decided by the language's own scheduler, not by
# anything in this file.
#
# `count_primes_range` below is an ordinary, unmarked `public fn` — no
# `local`/`sync`, no `import cluster.*`, no `remote_call`. Exactly like
# examples/distributed_primes/main.leo, nothing about its own code says
# "this might run on a peer node." The ONLY thing that knows about
# clustering at all is run_demo.sh, which launches two copies of this
# same package with `--cluster=enabled` so the scheduler has a peer to
# offload to under real load, and enables the REST gateway
# (`--enable-rest --rest-port=<port>`) on ONE of the two nodes only —
# the other is a pure cluster worker, exactly like distributed_primes'
# own `server` role.
#
# Each node prints its own NODE_LABEL right where the work happens, so
# a genuinely remote execution is visible directly in the PEER's own
# log/stdout, not inferred indirectly — same attribution technique
# distributed_primes uses, see its own header comment.
module examples.rest_cluster_demo.service

import net.rest
import io.console
import os.process

fn label() -> String
    match os.process.env("NODE_LABEL")
        Some(v: String) => return v
        None => return "?"

fn is_prime(n: Int) -> Bool
    match n < 2
        true => return false
        false => ()
    Int: i = 2
    loop
        match i * i > n
            true => break
            false => ()
        match n % i == 0
            true => return false
            false => ()
        i = i + 1
    return true

# The one function that actually does work. Unmarked (default) modifier
# — the scheduler, not this file, decides whether a given call runs
# here or gets shipped to the peer node once this host is under real
# CPU load (docs/distributed-scheduler-architecture.md §14).
public fn count_primes_range(range_start: Int, range_end: Int) -> Int
    io.console.println("  [" + label() + "] scanning [" + (range_start as String) + ", " + (range_end as String) + ")")
    Int: count = 0
    Int: n = range_start
    loop
        match n >= range_end
            true => break
            false => ()
        match is_prime(n)
            true =>
                count = count + 1
            false => ()
        n = n + 1
    return count

# GET /primes/{start}/{end} — the REST front door. This fn itself never
# migrates (driver.rest_gateway only ever runs where --enable-rest was
# passed) but the heavy work it calls into, count_primes_range, is free
# to run on either node.
callable public fn count_primes(range_start: Int, range_end: Int) -> Result(Int)
    count_primes.rest_route(RestRoute("/primes/{range_start}/{range_end}", "GET", "count_primes", false))
    match range_end <= range_start
        true => return Err(RestError(net.rest.HTTP_BAD_REQUEST, "range_end must be greater than range_start"))
        false => ()
    match range_end - range_start > 20000000
        true => return Err(RestError(net.rest.HTTP_BAD_REQUEST, "range too large for this demo (max 20,000,000)"))
        false => ()
    return Ok(count_primes_range(range_start, range_end))

public sync fn run() -> Int
    io.console.println("examples.rest_cluster_demo.service: nothing to run — see run_demo.sh")
    return 0
