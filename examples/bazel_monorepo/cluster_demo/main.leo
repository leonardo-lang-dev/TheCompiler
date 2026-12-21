# Cross-node dispatch consistency workload, riding on top of the
# "zero cluster code" `--cluster=enabled` bootstrap (docs/sdk-runtime.md
# §17 Phase O, `sdk/cluster/bootstrap.leo`) the same way the rest of this
# demo already does: TLS listen/join/gossip/admin routing all come from
# the runtime CLI flags alone (see `runtime/runner.c`), never written
# here. What THIS module adds, beyond the previous byte-identical copy of
# `tests/cluster_cli_node.leo`, is a small loop that repeatedly calls
# `cluster.scheduler.place_and_dispatch` — the real production placement
# decision (docs/distributed-scheduler-architecture.md §10), the same
# one `runtime/demo_multi_node_placement_test.sh` proves against bare
# host processes — and logs, every round, which node the scheduler
# routed to AND (independently) which node's own `compute_tag` actually
# executed, so a `docker logs` / scraped-metrics comparison can catch a
# real inconsistency (scheduler claims node X, but the tag embedded in
# the response says node Y) rather than just trusting the scheduler's
# own report of itself.
#
# `place_and_dispatch` needs ca_path/cert_path/key_path exactly like
# `cluster.rpc`'s other functions do — but those are `cluster.bootstrap`'s
# own private statics (populated from the SAME `--ca=`/`--cert=`/`--key=`
# CLI flags this container's `docker run`/compose `command:` already
# passes to the runtime), not exposed to a developer module. Rather than
# add a new accessor to `cluster.bootstrap` for this one demo, this
# module reads its OWN copies from environment variables set alongside
# the CLI flags (`CA_PATH`/`CERT_PATH`/`KEY_PATH`/`NODE_ID` — the exact
# same env-var convention `tests/demo_two_node_cluster.leo`'s own
# `env_or`/`env_int` helpers already established for this file's
# hand-wired predecessor). Unset (bare `demo_cli_cluster.sh`-style
# invocations, which set none of these) degrades to skipping the
# workload loop entirely — membership/gossip/observability still work
# exactly as before, nothing here is required for the base demo.
#
# `io.console.println` output from this loop only appears live in
# `docker logs -f` (rather than getting silently lost on a hard
# container stop) since runtime/io_ops.c's `leo_print` now flushes
# stdout after every write — found and fixed via exactly this workload
# (docs/status.md has the full investigation).
module tests.cluster_cli_node

import cluster.state
import cluster.scheduler
import core.bytes
import os.process
import os.time
import io.console

fn env_or(name: String, fallback: String) -> String
    match os.process.env(name)
        Some(v: String) => return v
        None => return fallback

static String: g_node_id = ""
static String: g_ca = ""
static String: g_cert = ""
static String: g_key = ""

# The remote-execution target: `place_and_dispatch` resolves this by
# qualified name (`tests.cluster_cli_node.compute_tag`) in the
# EXECUTING node's own Symbol Table, wherever the scheduler decided to
# route the call — could be this same node (a legitimate "local
# placement" outcome, not forced away the way the older placement demo
# does) or a real peer. `public fn`, not `sync` — this IS the remote
# dispatch target, invoked already-locally-by-construction via
# `leo_task_invoke`'s symbol resolution (same convention `tests.
# demo_two_node_cluster.compute_sum` already uses), not an ordinary
# call site the cross-node-dispatch sync fix (docs/driver-model.md §9)
# applies to.
#
# Embeds THIS node's own `g_node_id` in the response — the independent
# half of the consistency check: the caller compares this against
# `outcome.peer_id` (the scheduler's own claim about where it routed
# the call) to catch a real mismatch, not just trust one signal.
public fn compute_tag(payload: Array(Byte)) -> Array(Byte)
    String: tag = core.bytes.to_string(payload)
    return core.bytes.from_string(g_node_id + " executed(" + tag + ")")

stream dispatch_loop(Int)
    loop
        Int: n = cluster.state.peer_count()
        match n >= 1
            true => break
            false => os.time.sleep_millis(300)

    Int: round = 0
    loop
        String: task_id = g_node_id + "-tag-" + (round as String)
        Array(Byte): payload = core.bytes.from_string(g_node_id + ":round" + (round as String))
        match cluster.scheduler.place_and_dispatch(g_ca, g_cert, g_key, task_id, "tests.cluster_cli_node.compute_tag", payload, 1)
            Err(e: SchedulerError) =>
                io.console.eprintln(g_node_id + ": dispatch round " + (round as String) + " failed: " + e.message)
            Ok(outcome: PlacementOutcome) =>
                # outcome.result is EMPTY when placed_locally — place_and_
                # dispatch's own "local" branch never invokes compute_tag
                # at all (see its own doc comment), so there's genuinely
                # nothing to decode there.
                String: executed_by = "(local, no remote result)"
                match outcome.result.len() > 0
                    true =>
                        executed_by = core.bytes.to_string(outcome.result)
                    false => ()
                String: claimed = outcome.peer_id
                match outcome.placed_locally
                    true =>
                        claimed = g_node_id
                    false => ()
                io.console.println(g_node_id + ": dispatch round " + (round as String) + " — scheduler routed to '" + claimed + "', response says '" + executed_by + "'")
        round = round + 1
        os.time.sleep_millis(3000)

public fn run() -> Int
    g_node_id = env_or("NODE_ID", "")
    g_ca = env_or("CA_PATH", "")
    g_cert = env_or("CERT_PATH", "")
    g_key = env_or("KEY_PATH", "")

    match g_node_id == "" or g_ca == "" or g_cert == "" or g_key == ""
        true => ()
        false =>
            start stream dispatch_loop
    return 0
