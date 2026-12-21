# tools.deploy.cluster — cluster lifecycle management (tooling spec's
# cluster.leo): init/status/join/leave/drain/remove, driven by the same
# `cluster.rpc` admin wire protocol `leonardo-c cluster list|shutdown|
# inspect` already speaks (see sdk/cluster/admin_cli.leo).
#
# Every function below needs a target Peer + mTLS credential paths for
# the cluster named by its `name`/`node` argument — resolving "which
# host:port and which cert files does cluster 'prod' use" is
# tools.deploy.config's job (ConfigMap/Secret lookup), not yet wired.
# Stubs until that resolution exists; once it does, these become thin
# cluster.rpc.admin_list/admin_shutdown callers, reusing the exact same
# RPC surface admin_cli.leo already exercises against a live node — no
# new wire protocol needed here.
module tools.deploy.cluster

import tools.deploy.builder
import os.time

fn not_wired(what: String) -> DeployError
    return DeployError(what + ": needs tools.deploy.config to resolve the target node + mTLS credentials — not yet implemented")

# Real event source pending — see the module header. Never emits until
# wired to a live poll of cluster.rpc's admin_inspect (or a push
# notification from the node itself).
fn poll_cluster_state() -> Option(String)
    return None

public stream cluster_events(evento: String)
    loop
        match poll_cluster_state()
            Some(e: String) => push e
            None            => os.time.sleep_millis(200)

public fn init_cluster(name: String, seed: String) -> Result(String)
    return Err(not_wired("init_cluster"))

public fn cluster_status(name: String) -> Result(String)
    return Err(not_wired("cluster_status"))

public fn drain_node(node: String) -> Result(Bool)
    return Err(not_wired("drain_node"))

public fn remove_node(node: String) -> Result(Bool)
    return Err(not_wired("remove_node"))
