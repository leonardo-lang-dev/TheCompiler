# tools.deploy.health — non-HTTP health surface for the deploy CLI
# (`leonardo deploy health --cluster=prod`). The HTTP probe endpoints
# K8s itself hits (`GET /health/live`, `GET /health/ready`) already live
# in cluster.observability, bound to the node's own port — this module
# is the CLI-side equivalent for an operator running the tool directly,
# reusing cluster.observability's exact readiness definition (see its
# `is_ready()`) rather than a second one.
module tools.deploy.health

import cluster.observability
import cluster.state
import os.time

# Liveness is trivially true if this code is executing at all — no
# process-external check needed (matches the spec's `runtime.is_alive()`
# intent).
public sync fn liveness() -> Bool
    return true

public sync fn readiness() -> Bool
    return cluster.observability.is_ready()

public type ClusterMetrics(peer_count: Int, task_count: Int, token_count: Int)

public sync fn cluster_metrics() -> ClusterMetrics
    return ClusterMetrics(peer_count: cluster.state.peer_count(), task_count: cluster.state.task_count(), token_count: cluster.state.token_count())

# Real event source pending — see poll_cluster_state's twin in
# tools.deploy.cluster for the same reasoning (never emits until wired
# to a live source; backs off rather than busy-spins in the meantime).
fn poll_health() -> Option(ClusterMetrics)
    return None

public stream health_events(evento: ClusterMetrics)
    loop
        match poll_health()
            Some(h: ClusterMetrics) => push h
            None                    => os.time.sleep_millis(200)

# Placeholder for the spec's `agent health_analyzer(cluster)` — `agent`/
# `prompt(...)` aren't real Leonardo constructs yet (see the paused
# ai.core.lib design discussion). Once they land this becomes a genuine
# `agent` block; for now it's a plain fn returning the same facts an
# agent prompt would be given, so callers can already be written against
# a stable shape.
public fn health_analyzer() -> ClusterMetrics
    return cluster_metrics()
