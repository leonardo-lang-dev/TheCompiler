# A real Leonardo *cluster*, running as N Docker containers — zero cluster code

Unlike `../https_server/` (independent, unaware-of-each-other replicas),
this is the real thing: containers that actually find each other, join a
cluster over mutual TLS, gossip, and route real work to each other —
Leonardo's own distributed scheduler (`cluster.rpc`/`cluster.gossip`/
`cluster.scheduler`), not app-level networking.

"Zero cluster code" describes the MEMBERSHIP mechanism specifically
(TLS listen/join/gossip/admin routing — entirely `--cluster=enabled`
CLI flags, nothing written in `main.leo` for any of it, unchanged since
this title was written). `main.leo` does now carry a small amount of
code on top of that — the `dispatch_loop` workload described under
"Workload: real cross-node dispatch" below, which drives real
`cluster.scheduler.place_and_dispatch` calls to demonstrate cross-node
execution consistency, not just membership consistency.

## Correction from an earlier version of this demo

The first version of this demo (`main.leo` = a copy of
`tests/demo_two_node_cluster.leo`) hand-wired cluster membership in
Leonardo application code: `cluster.rpc.join(...)`, `cluster.gossip.
configure(...)`, a nine-lambda `cluster.rpc.handle_one` accept loop, all
written out in `run()`. **That was the wrong vehicle.** Leonardo's runtime
already has a CLI-driven, "zero developer code" cluster bootstrap
(`docs/sdk-runtime.md` §17 Phase O, implemented in `sdk/cluster/
bootstrap.leo`, predating this demo): `leonardo-c run`/the `leonardo`
runtime binary itself accepts `--cluster=enabled --ca=... --cert=...
--key=... --rpc-port=N --obs-port=N --node-id=name [--gossip-node=
host:port] [--gossip-node2=host:port]`, `dlsym`s a force-bundled SDK
module (`cluster.bootstrap.configure`/`__leo_main`) and runs the entire
TLS-listen/join/gossip/accept-loop lifecycle on a second thread — no
cluster import, no accept loop, nothing cluster-related in the
developer's own module at all. Already proven on bare same-host processes
by `runtime/demo_cli_cluster.sh` against `tests/cluster_cli_node.leo`
(literally `public fn run() -> Int \n return 0`).

This version of the demo uses that mechanism. `main.leo` is now a copy of
`tests/cluster_cli_node.leo`, not `tests/demo_two_node_cluster.leo` — the
container is running exactly the same "zero code" node
`demo_cli_cluster.sh` already validates, just addressed over Docker's
per-network DNS instead of `127.0.0.1`.

## No discovery — a single seed address, resolved by Docker's own DNS

Same as before: Leonardo itself has no mDNS/registry/API-scan discovery
anywhere in the SDK — `--gossip-node=host:port` takes one address, dialed
as given. What makes container-to-container joining work at all is
Docker's own per-network embedded DNS (`docker network create
leo-cluster-net`, a *user-defined* bridge — the default bridge doesn't do
name resolution) resolving another attached container's `--name`.

## The old flags-only-4-node limit — fixed, no longer applies

`cluster.bootstrap.leo` exposes exactly two seed slots:
`--gossip-node`/`--gossip-node2`. For a while that capped this demo at a
3-node full mesh (node-c joins both node-a and node-b — 2 joins covers
it) — a 4th node would need to join three peers with only two slots
available. That gap is now closed by `cluster.gossip`'s cluster-wide
peer-list propagation (`announce_peers`/`on_peer_announce`, see
`docs/status.md`): a node only needs to directly join *some* member of
the cluster — the full membership list propagates transitively from
there over the existing `OP_DRIVER_MSG` channel, on a short periodic
ticker, self-healing on real departures. **Validated at 4 real
containers below** — node-d joins only node-a/node-b (the same two-slot
constraint as before) and still ends up in a genuine full mesh with
node-c, which it never dials.

## Two real gaps this rebuild found in the flags-only path itself, both fixed at the source

Getting this demo working on the CLI-driven path (not worked around in
the demo) surfaced two genuine, pre-existing gaps in `--cluster=enabled`
that the bare-process `demo_cli_cluster.sh` never exercised (same host,
same defaults, never needed either fix):

1. **`--cluster=enabled` didn't force-bundle `cluster.bootstrap` at
   `leonardo-c build` time, only at `run` time.** Exactly what
   `docs/sdk-runtime.md` §17 already called out as remaining future work.
   A container ships a *prebuilt* package zip plus the bare `leonardo`
   runtime binary — no `leonardo-c`, so no `run`. Closed by adding
   `--cluster=enabled` support to `cmd_build` (`compiler/src/main.rs`),
   mirroring `cmd_run`'s existing force-bundle call, plus a
   `cluster_enabled` attr on `bazel/leonardo/defs.bzl`'s `leonardo_binary`
   rule (set below).
2. **`cluster.bootstrap.leo` hardcoded `"127.0.0.1"` as the address a
   node advertises to peers** — the exact same bug already found and
   fixed in the old hand-wired `tests/demo_two_node_cluster.leo` (its own
   `MY_HOST`), just not yet fixed on the CLI-driven path because nothing
   had run it across real hosts before. Closed with a new `--my-host=`
   flag (`runner.c` parses it, forwards it as the final argument to
   `cluster.bootstrap.configure`, which now threads it through instead of
   the literal). Confirmed with `/peers`: before the fix, node-a saw
   node-b at `127.0.0.1` (itself); after, at `node-b`.

`runtime/demo_cli_cluster.sh` (same-host, default `--my-host=127.0.0.1`)
was re-run after both fixes — still all-green, zero behavior change for
that case.

## Build

```bash
cd examples/bazel_monorepo/cluster_demo
./gen_certs.sh   # generates certs for node-a through node-d
cd ..
bazel build --noenable_bzlmod //cluster_demo:cluster_pod_payload
cp bazel-bin/cluster_demo/cluster_pod_payload.tar cluster_demo/cluster_pod_payload.tar
docker build -t leo-cluster-node -f cluster_demo/Dockerfile cluster_demo/
```

The image built above is exactly what both paths below run — the
manual `docker run` walkthrough (`## Run: N nodes`, useful for seeing
each step individually) and `docker-compose.yml` (below, the same
4-node full mesh in one command). Pick one; they're not meant to run
side by side (same fixed internal ports/node-ids).

## Automated: docker-compose, a real cross-node workload, and metrics logging

`docker-compose.yml` (this directory) automates the manual `docker run`
sequence below into one command — same image, same flags, same 4-node
full mesh (node-c/node-d each join only 2 of the 3 other nodes; full
mesh comes from `cluster.gossip`'s own transitive peer-list propagation,
same as the manual walkthrough):

```bash
docker compose up -d
```

Ports 58700-58703 map to node-a through node-d's observability endpoints
on the host, same as the manual walkthrough's `-p` flags.

### Workload: real cross-node dispatch

Unlike the plain manual walkthrough's node (`tests/cluster_cli_node.leo`,
zero cluster code — proves membership/gossip consistency only),
`main.leo` here also runs a small background loop
(`dispatch_loop`) that calls `cluster.scheduler.place_and_dispatch` —
the real production placement decision
(docs/distributed-scheduler-architecture.md §10) — once every 3 seconds,
targeting this same node's own `compute_tag` function by qualified
name. Watch it live:

```bash
docker compose logs -f node-a
```

Each round logs two independent signals that should always agree:
*which* node the scheduler's own `PlacementOutcome.peer_id` claims it
routed to, and *which* node's own `compute_tag` actually says it ran
(embedded in the response bytes) — a real inconsistency between the two
(scheduler claims node X, response says node Y) would mean a genuine
cross-node dispatch bug, not just a membership/gossip one. `docker
compose logs -f` showing this live, not just in a final batch, depends
on `runtime/io_ops.c`'s `leo_print` flushing stdout after every write
(fixed alongside this workload — see `docs/status.md` for the
investigation that found the gap: a `--cluster=enabled` node stays alive
indefinitely rather than exiting normally, so unflushed `println` output
sitting in libc's own stdout buffer was silently lost on every ordinary
container stop, not just delayed).

### Metrics logging for offline analysis

`scrape_metrics.sh` polls every node's `GET /metrics/prometheus`
(docs/driver-model.md §8) on an interval and appends one NDJSON line per
node per scrape to a log file — the piece `docker compose logs` doesn't
give you: trending `peer_count`/`token_count`/`task_count`/
`capacity_available_slots` over time, independent of the dispatch
workload's own log lines.

```bash
./scrape_metrics.sh metrics.ndjson 5   # every 5s, until Ctrl-C
```

Each line: `{"ts":<unix_seconds>,"node":"node-a","reachable":true,
"peer_count":N,"token_count":N,"task_count":N,
"capacity_available_slots":N}` (or `"reachable":false` with no other
fields, if that scrape missed — expected during the first few seconds
before a node's observability endpoint comes up). Directly `jq`-able,
e.g. peer_count over time for one node:

```bash
jq 'select(.node=="node-a") | .peer_count' metrics.ndjson
```

or a quick full-mesh convergence check across all four:

```bash
jq -s 'group_by(.ts) | map({ts: .[0].ts, peer_counts: map(.peer_count)})' metrics.ndjson
```

### Cleanup

```bash
docker compose down
```

## Run: 2 nodes (manual, step by step)

Every per-instance value is a CLI flag appended after the image name —
nothing is baked into the image. `main.leo`'s own `dispatch_loop`
workload (see "Workload: real cross-node dispatch" above) additionally
reads `NODE_ID`/`CA_PATH`/`CERT_PATH`/`KEY_PATH` from the environment
(`-e` below) — the same values as the `--node-id=`/`--ca=`/`--cert=`/
`--key=` flags, duplicated because `cluster.bootstrap.leo`'s own copies
of these paths aren't exposed to a developer module (see main.leo's own
header comment). Omitting the `-e` flags degrades to skipping the
workload loop entirely — membership/gossip/observability still work.

```bash
docker network create leo-cluster-net

docker run -d --name node-a --network leo-cluster-net -p 58700:58700 \
  -e NODE_ID=node-a -e CA_PATH=/app/certs/ca.pem \
  -e CERT_PATH=/app/certs/node-a.pem -e KEY_PATH=/app/certs/node-a.key \
  leo-cluster-node \
  --cluster=enabled --ca=/app/certs/ca.pem \
  --cert=/app/certs/node-a.pem --key=/app/certs/node-a.key \
  --rpc-port=58600 --obs-port=58700 --my-host=node-a \
  --node-id=node-a --cluster-id=leo-demo-cluster
sleep 2   # give node-a's accept loop a moment to actually be listening

docker run -d --name node-b --network leo-cluster-net -p 58701:58700 \
  -e NODE_ID=node-b -e CA_PATH=/app/certs/ca.pem \
  -e CERT_PATH=/app/certs/node-b.pem -e KEY_PATH=/app/certs/node-b.key \
  leo-cluster-node \
  --cluster=enabled --ca=/app/certs/ca.pem \
  --cert=/app/certs/node-b.pem --key=/app/certs/node-b.key \
  --rpc-port=58600 --obs-port=58700 --my-host=node-b \
  --node-id=node-b --cluster-id=leo-demo-cluster \
  --gossip-node=node-a:58600
```

`--my-host=` is the address THIS node advertises to peers — without it,
every node advertises itself as `127.0.0.1` (the default, correct only
for same-host processes), so a peer would try to call it back at its
*own* loopback address instead of the real container name.

## Run: 3 nodes, genuine full mesh

Add node-c, joining **both** already-running nodes via the two available
seed slots:

```bash
docker run -d --name node-c --network leo-cluster-net -p 58702:58700 \
  -e NODE_ID=node-c -e CA_PATH=/app/certs/ca.pem \
  -e CERT_PATH=/app/certs/node-c.pem -e KEY_PATH=/app/certs/node-c.key \
  leo-cluster-node \
  --cluster=enabled --ca=/app/certs/ca.pem \
  --cert=/app/certs/node-c.pem --key=/app/certs/node-c.key \
  --rpc-port=58600 --obs-port=58700 --my-host=node-c \
  --node-id=node-c --cluster-id=leo-demo-cluster \
  --gossip-node=node-a:58600 --gossip-node2=node-b:58600
```

Check any node's view: `curl http://localhost:<host-port>/peers` /
`/metrics`.

Same port also serves `GET /metrics/prometheus` — Prometheus
text-exposition format (`leonardo_peer_count`/`leonardo_token_count`/
`leonardo_task_count`/`leonardo_capacity_available_slots`), via the
`driver.metrics` module bundled into `default-driver/runtime-drivers.zip`
alongside `driver.globalmemory`/`driver.network` — no image change, no
extra flag, works automatically once the image is rebuilt from a
distribution that includes it (`docs/driver-model.md` §8,
`docs/k8s-autoscaling-metrics-design.md`):

```bash
curl http://localhost:58700/metrics/prometheus
```

This is the endpoint a GKE deployment would point **GKE Managed
Service for Prometheus** or **KEDA**'s Prometheus scaler at for
application-aware autoscaling, instead of falling back to generic
CPU/memory (`docs/k8s-autoscaling-metrics-design.md` §5 sketches the
full pipeline — `PodMonitoring`/`ServiceMonitor` scrape config, KEDA/HPA
wiring — this demo only proves the endpoint itself is real and reachable
on the same port the existing JSON `/metrics`/`/peers` already use).

## Run: 4 nodes, full mesh despite the two-seed-slot limit

Add node-d, joining only node-a and node-b — **never node-c directly**,
the exact blind spot the old two-slot limit used to leave uncovered:

```bash
docker run -d --name node-d --network leo-cluster-net -p 58703:58700 \
  -e NODE_ID=node-d -e CA_PATH=/app/certs/ca.pem \
  -e CERT_PATH=/app/certs/node-d.pem -e KEY_PATH=/app/certs/node-d.key \
  leo-cluster-node \
  --cluster=enabled --ca=/app/certs/ca.pem \
  --cert=/app/certs/node-d.pem --key=/app/certs/node-d.key \
  --rpc-port=58600 --obs-port=58700 --my-host=node-d \
  --node-id=node-d --cluster-id=leo-demo-cluster \
  --gossip-node=node-a:58600 --gossip-node2=node-b:58600
```

Within a couple of gossip-ticker intervals, node-c and node-d each learn
about the other purely through transitive propagation via node-a/node-b —
check `/peers` on either to see the other's real container hostname.

## Node churn: departure + rejoin through survivors

A scenario the demo hadn't covered before: bring up 2 nodes, add a 3rd,
gracefully shut down the *seed* (node-a — the one every other node
originally joined through), then add a 4th node that joins only through
survivors, never through the now-dead seed.

```bash
# ... node-a, node-b, node-c up as above (2-node then 3-node steps) ...

# Graceful shutdown of the seed, driven from the host against node-a's
# exposed RPC port (needs -p 58600:58600 on node-a's `docker run`):
leonardo-c cluster shutdown self --node=127.0.0.1:58600 \
    --ca=certs/ca.pem --cert=certs/node-d.pem --key=certs/node-d.key

# node-b and node-c should each drop to peer_count:1 within ~1s (the
# graceful-departure fix, docs/status.md) — no gossip-interval wait needed.

# node-d joins the SURVIVORS, not the dead seed:
docker run -d --name node-d --network leo-cluster-net -p 58703:58700 \
  -e NODE_ID=node-d -e CA_PATH=/app/certs/ca.pem \
  -e CERT_PATH=/app/certs/node-d.pem -e KEY_PATH=/app/certs/node-d.key \
  leo-cluster-node \
  --cluster=enabled --ca=/app/certs/ca.pem \
  --cert=/app/certs/node-d.pem --key=/app/certs/node-d.key \
  --rpc-port=58600 --obs-port=58700 --my-host=node-d \
  --node-id=node-d --cluster-id=leo-demo-cluster \
  --gossip-node=node-b:58600 --gossip-node2=node-c:58600
```

## Validated

**2 nodes**: `node-a`'s `/metrics` shows `peer_count:1` once node-b joins;
`/peers` on each lists the *other* container's real name
(`"host":"node-b"` on node-a, `"host":"node-a"` on node-b) — proof the
join round-trip and the address each side advertises are both genuinely
container-to-container, not a local-loopback artifact.

**3 nodes**: `/metrics` on all three shows `peer_count:2` — node-a
`["node-b","node-c"]`, node-b `["node-a","node-c"]`, node-c
`["node-a","node-b"]` — genuine full mesh, not a star, reached with zero
lines of cluster code in `main.leo`.

**4 nodes**: all four containers converge to `peer_count:3` — node-c and
node-d each end up listing the other by real container hostname
(`"host":"node-d"` on node-c, `"host":"node-c"` on node-d), despite
neither ever dialing the other directly. Previously this demo capped out
at 3 nodes for exactly this reason; now genuinely validated at 4.

**Node churn (2 → 3 → seed departs → 4th joins survivors)**: node-b and
node-c both drop to `peer_count:1` within ~1s of node-a's graceful
`cluster shutdown self` — no gossip-interval wait, confirming the
graceful-departure resurrection fix (`docs/status.md`) holds in a real
multi-container deployment, not just bare processes. node-d then joins
via node-b/node-c only and the three survivors converge cleanly to
`peer_count:2` each — `/peers` on every node lists exactly the two other
live nodes, node-a genuinely gone everywhere, no ghost entries.

**Image size**: `docker save` of the built image is ~13MB (the
`docker images`/`docker inspect` "disk usage" figure can read much
higher — ~50MB observed — under the containerd snapshotter when multiple
platform manifests get pulled into the local content store; the actual
exportable/pushable image, which is what matters for deployment, is the
`docker save` figure).

Rebuilt clean (`bazel clean` → rebuild → `docker build` → N-node run)
before committing.

## Cleanup

```bash
docker rm -f node-a node-b node-c node-d
docker rmi leo-cluster-node
docker network rm leo-cluster-net
```
