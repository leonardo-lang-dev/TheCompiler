# sdk_cluster_network_test.leo — Arc B integration coverage (see
# docs/status.md): proves the reverse symtable lookup + local execution
# chain actually works, not just that each piece compiles.
#
# Single-node (no real peers) so `push_to_peers` is a genuine no-op every
# time (cluster.state.list_peers() is empty) — this test is entirely
# about the LOCAL half of the chain: `net.tcp.listen(port).serve(handler)`
# -> driver.network.serve_stream's own reverse lookup
# (leo_symtable_name_for_stream_handler) -> cluster.network.configure(port,
# name) -> a real KIND_PORT row landing in runtime.core.ffi.NetTopo,
# exactly like a peer would see it via a live ConfigSnapshot exchange.
#
# `accept_loop` below is a genuinely captureless, public, top-level
# function — the ONLY shape the reverse lookup can ever resolve (an
# inline lambda literal's captures can't be reconstructed as "just a
# function pointer" on another node — see cluster.network's own
# apply_entry doc comment). `handle_one` is deliberately declared but
# never actually exercised for connections here; this test only checks
# the CONFIGURATION side effect of calling `.serve()`, not the full
# TCP round-trip already covered by sdk_net_serve_test.leo.
module tests.sdk_cluster_network_test

import net.tcp
import cluster.network
import runtime.core.ffi.NetTopo as NetTopo
import core.testing

# Below 32768, outside Linux's ephemeral port range (32768-60999 by
# default): a fixed port inside it can be handed to any outgoing
# connection on the machine, and then this listen fails ("listen
# succeeded" failed about one suite run in five while it was 59790).
const Int: PORT = 31790

public fn accept_loop(conns: Stream(Int)) -> ()
    Cursor(Int): cur = conns.subscribe()
    loop
        match cur.read()
            Some(h: Int) => ()
            None => break
    return ()

# Scans NetTopo for a KIND_PORT row whose data matches `port` (as a
# String, matching configure()'s own encoding) and whose
# handler_qualified_name matches `expected_handler` — mirrors
# cluster.network.snapshot()'s own list_all_count/list_all_hash_at
# iteration, since NetTopo's chain-hash formula is cluster.network's own
# private implementation detail, not something this test should have to
# reproduce independently.
fn find_port_entry(port: Int, expected_handler: String) -> Bool
    String: port_str = port as String
    Int: n = NetTopo.leo_nettopo_list_all_count()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        String: h = NetTopo.leo_nettopo_list_all_hash_at(i)
        match NetTopo.leo_nettopo_get_kind(h) == cluster.network.KIND_PORT
            false => ()
            true =>
                match NetTopo.leo_nettopo_get_data(h) == port_str
                    false => ()
                    true =>
                        match NetTopo.leo_nettopo_get_handler_qualified_name(h) == expected_handler
                            true => return true
                            false => ()
        i = i + 1
    return false

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    cluster.network.configure_cluster("test-node", "", "", "")

    match net.tcp.listen(PORT)
        Err(e: NetError) =>
            t.assert_true("listen succeeded", false)
        Ok(listener) =>
            match listener.serve(accept_loop)
                Err(e: NetError) =>
                    t.assert_true("serve() registered: " + e.message, false)
                Ok(_) =>
                    t.assert_true(
                        "serve() propagated a real KIND_PORT row via the reverse-lookup Integration point",
                        find_port_entry(PORT, "tests.sdk_cluster_network_test.accept_loop")
                    )

    t.print_summary("cluster.network (Arc B: reverse-lookup Integration point + local KIND_PORT execution)")
    return t.failed
