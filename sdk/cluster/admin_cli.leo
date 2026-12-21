# cluster.admin_cli — the Leonardo-side half of `leonardo-c cluster
# list|shutdown|inspect`. `leonardo-c` (Rust, see main.rs's `cmd_cluster`)
# compiles+packages this module on the fly and runs it through the SAME
# `leonardo` runtime loader `leonardo-c run` already uses — reusing
# `cluster.rpc`'s real TLS/serde/wire-framing machinery instead of
# reimplementing an admin client in Rust (CLAUDE.md: "Leonardo prima, C
# solo se irriducibile" — the wire protocol IS Leonardo's own, so the
# natural place to speak it back is Leonardo, not a second
# reimplementation on the Rust side).
#
# Config travels via env vars, not a dedicated FFI `configure()` call —
# same pattern `tests/demo_two_node_cluster.leo`'s own `env_or`/`env_int`
# helpers already use. A one-shot CLI invocation has no "configure once,
# then run forever" lifecycle need the persistent `cluster.bootstrap`
# node actually has, so there's nothing a `configure()`-before-`run()`
# split over dlsym would buy here that env vars don't already give for
# free (and env vars need zero runner.c changes).
#
# Every fn below is `sync`, not the default modifier — for the same
# uniform, easy-to-audit contract used throughout this sweep (see
# cluster.state.leo's header for the incident this whole sweep found).
# This module is architecturally NEVER loaded into a live, scheduler-
# controlled cluster node package (main.rs's `cmd_cluster` compiles+runs
# it as its own ephemeral, one-shot process purely to dial a target node
# from OUTSIDE the cluster) — so there's no reachable bug at today's call
# boundary. `sync` here is defense-in-depth against this module ever
# being imported into a live node's package later, and keeps env_or/
# env_int's implicit dependency on THIS process's own environment
# variables honestly documented rather than silently relying on nobody
# ever calling them from a dispatchable context.
module cluster.admin_cli

import cluster.rpc
import os.process
import io.console

sync fn env_or(name: String, fallback: String) -> String
    return os.process.env(name) otherwise fallback

sync fn env_int(name: String, fallback: Int) -> Int
    String: raw = os.process.env(name) otherwise ""
    return (raw as Int) otherwise fallback

sync fn do_list(target: Peer, ca: String, cert: String, key: String) -> Int
    match cluster.rpc.admin_list(target, ca, cert, key, "leonardo-c cluster list")
        Err(e: RpcError) =>
            io.console.println("error: " + e.message)
            return 1
        Ok(resp: AdminListResponse) =>
            io.console.println("node: " + resp.self_node_id)
            Int: n = resp.peers.len()
            match n == 0
                true => io.console.println("  (no known peers)")
                false => ()
            Int: i = 0
            loop
                match i >= n
                    true => break
                    false => ()
                AdminPeerInfo: p = resp.peers.get(i)
                io.console.println("  " + p.node_id + "  " + p.host + ":" + (p.port as String) + "  rtt=" + (p.rtt_ms as String) + "ms  capacity=" + (p.capacity as String))
                i = i + 1
            return 0

sync fn scope_or_self(scope: String) -> String
    match scope == ""
        true => return "self"
        false => return scope

sync fn do_shutdown(target: Peer, ca: String, cert: String, key: String, scope_arg: String) -> Int
    String: scope = scope_or_self(scope_arg)
    match cluster.rpc.admin_shutdown(target, ca, cert, key, scope)
        Err(e: RpcError) =>
            io.console.println("error: " + e.message)
            return 1
        Ok(a: Ack) =>
            match a.ok
                true =>
                    io.console.println("shutdown (" + scope + ") acknowledged")
                    return 0
                false =>
                    io.console.println("shutdown rejected: " + a.reason)
                    return 1

sync fn inspect_value(resp: AdminInspectResponse, metric: String) -> String
    match metric == "peer_count"
        true => return resp.peer_count as String
        false =>
            match metric == "token_count"
                true => return resp.token_count as String
                false => return resp.task_count as String

sync fn do_inspect(target: Peer, ca: String, cert: String, key: String, metric: String) -> Int
    match cluster.rpc.admin_inspect(target, ca, cert, key, metric)
        Err(e: RpcError) =>
            io.console.println("error: " + e.message)
            return 1
        Ok(resp: AdminInspectResponse) =>
            match resp.found
                false =>
                    io.console.println("unknown metric: '" + metric + "'")
                    return 1
                true =>
                    io.console.println("node: " + resp.node_id)
                    match metric == ""
                        true =>
                            io.console.println("  peer_count=" + (resp.peer_count as String))
                            io.console.println("  token_count=" + (resp.token_count as String))
                            io.console.println("  task_count=" + (resp.task_count as String))
                        false =>
                            io.console.println("  " + metric + "=" + inspect_value(resp, metric))
                    return 0

sync fn do_hot_deploy(target: Peer, ca: String, cert: String, key: String, new_app_path: String) -> Int
    match cluster.rpc.admin_hot_deploy(target, ca, cert, key, new_app_path)
        Err(e: RpcError) =>
            io.console.println("error: " + e.message)
            return 1
        Ok(resp: AdminHotDeployResponse) =>
            match resp.ok
                true =>
                    io.console.println(resp.report)
                    return 0
                false =>
                    io.console.println("hot-deploy failed: " + resp.reason)
                    return 1

public sync fn run() -> Int
    String: host = env_or("LEONARDO_ADMIN_HOST", "127.0.0.1")
    Int: port = env_int("LEONARDO_ADMIN_PORT", 0)
    String: ca = env_or("LEONARDO_ADMIN_CA", "")
    String: cert = env_or("LEONARDO_ADMIN_CERT", "")
    String: key = env_or("LEONARDO_ADMIN_KEY", "")
    String: action = env_or("LEONARDO_ADMIN_ACTION", "")
    String: arg = env_or("LEONARDO_ADMIN_ARG", "")

    match port == 0
        true =>
            io.console.println("error: --node=host:port is required")
            return 1
        false => ()

    Peer: target = Peer(host: host, port: port)

    match action == "list"
        true => return do_list(target, ca, cert, key)
        false =>
            match action == "shutdown"
                true => return do_shutdown(target, ca, cert, key, arg)
                false =>
                    match action == "inspect"
                        true => return do_inspect(target, ca, cert, key, arg)
                        false =>
                            match action == "hot-deploy"
                                true => return do_hot_deploy(target, ca, cert, key, arg)
                                false =>
                                    io.console.println("error: unknown action '" + action + "'")
                                    return 1
