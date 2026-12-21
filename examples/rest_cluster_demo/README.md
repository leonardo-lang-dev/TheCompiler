# REST + 2-node cluster — a curl-able endpoint whose work may run on either node

This project's two biggest recent pieces of work, combined into one demo:

- **`driver.rest_gateway`** (tasks #238-260) — a `callable` fn reachable
  from outside the process over plain HTTP/1.1 + JSON, no server
  bootstrap module needed.
- **`driver.cluster`**'s transparent scheduler (docs/distributed-
  scheduler-architecture.md §14) — the same mechanism
  `examples/distributed_primes` already demonstrates: an ordinary,
  unmarked `public fn` may run on the local node or get shipped to a
  peer node, decided entirely by the scheduler, entirely at runtime.

`service.leo` contains exactly one `callable public fn` (the REST front
door) and one plain `public fn` doing the actual work:

```
public fn count_primes_range(range_start: Int, range_end: Int) -> Int
    ...

callable public fn count_primes(range_start: Int, range_end: Int) -> Result(Int)
    count_primes.rest_route(RestRoute("/primes/{range_start}/{range_end}", "GET", "count_primes", false))
    ...
    return Ok(count_primes_range(range_start, range_end))
```

`count_primes_range` never mentions clustering — no `import cluster.*`,
no `remote_call`. Whether a given `GET /primes/{a}/{b}` request actually
gets counted on the node that answered the HTTP request, or on the
*other* cluster node, is decided per-call by the language's own
scheduler under real load. Nothing in `service.leo` would need to
change to run this on one node or on ten.

## Topology

Two copies of the SAME package:

- **node-a** — `--cluster=enabled` (seed) AND `--enable-rest
  --rest-port=<port>`. The only node that answers HTTP; also a full
  cluster member, so its own scheduler can run `count_primes_range`
  locally or ship it to node-b.
- **node-b** — `--cluster=enabled` only, joins node-a. A pure cluster
  worker — never opens the REST port, exactly like
  `distributed_primes`' own `server` role.

Only the demo SCRIPT knows the word "cluster" — `service.leo` doesn't.

## Run it

```bash
runtime/demo_rest_cluster_2node.sh
```

The script:

1. generates mTLS test certs (`runtime/gen_test_certs.sh`);
2. starts node-a (`--cluster=enabled` + `--enable-rest
   --rest-port=...`) and waits for the REST port to open;
3. starts node-b (`--cluster=enabled`, `--gossip-node=` node-a) and
   waits for it to join;
4. calls the REST endpoint with plain `curl` while the cluster is
   unloaded (a small range, and an invalid-range → 400 via
   `net.rest.RestError`);
5. saturates all but one CPU core for real, then calls
   `GET /primes/0/2000000` (148,933 primes below 2,000,000) five times
   under that load — every response's count is asserted correct, a hard
   pass/fail;
6. reports whether node-b's OWN log shows it scanned a range this run —
   informational only, exactly like `demo_distributed_primes.sh`'s own
   note explains: cross-node dispatch under synthetic load on a shared
   CI-style host is best-effort, never a correctness signal on its own.
   The one thing always asserted as a hard pass/fail is correctness —
   every count reaching the curl client intact, regardless of which
   node actually computed it.

## Prerequisites

This repo built: `cargo build` (compiler) and `make -C runtime` (SDK +
runtime + default-driver zip, which already bundles
`driver.rest_gateway`) from the repo root.

## Files

| File | Role |
|---|---|
| `service.leo` | One `callable public fn` (the REST front door) and one plain `public fn` (the actual work) — the whole application. |
| `../../runtime/demo_rest_cluster_2node.sh` | Starts both nodes, drives it with `curl`, asserts correctness under real load, reports cross-node dispatch as informational. |
