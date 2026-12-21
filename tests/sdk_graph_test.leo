module tests.sdk_graph_test

import core.datatype.Graph
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # undirected weighted graph
    Graph(String, Int): g = Graph(directed: false, vertex_data: [], adj_to: [], adj_weight: [])
    Int: a = g.add_vertex("A")
    Int: b = g.add_vertex("B")
    Int: c = g.add_vertex("C")
    Int: d = g.add_vertex("D")
    t.assert_eq_int("vertex_count after 4 adds", g.vertex_count(), 4)
    t.assert_eq_int("a is 0", a, 0)
    t.assert_eq_int("d is 3", d, 3)
    t.assert_true("vertex_data_of a", g.vertex_data_of(a) == "A")

    g.add_edge(a, b, 5)
    g.add_edge(b, c, 3)
    g.add_edge(a, c, 10)

    t.assert_true("undirected: a has edge to b", g.has_edge(a, b))
    t.assert_true("undirected: b has edge to a (reverse)", g.has_edge(b, a))
    t.assert_false("no edge a-d", g.has_edge(a, d))
    t.assert_eq_int("degree of a", g.degree(a), 2)
    t.assert_eq_int("degree of d", g.degree(d), 0)

    match g.edge_weight(a, b)
        Some(w: Int) => t.assert_eq_int("weight a-b", w, 5)
        None => t.assert_true("weight a-b should be Some", false)
    match g.edge_weight(b, a)
        Some(w: Int) => t.assert_eq_int("weight b-a (reverse) matches", w, 5)
        None => t.assert_true("weight b-a should be Some", false)
    match g.edge_weight(a, d)
        Some(w: Int) => t.assert_true("weight a-d should be None", false)
        None => t.assert_true("weight a-d correctly None", true)

    Array(Int): nbrs_a = g.neighbors(a)
    t.assert_eq_int("neighbors of a count", nbrs_a.len(), 2)

    Array(Int): bfs_order = g.bfs(a)
    t.assert_eq_int("bfs visits 3 connected vertices", bfs_order.len(), 3)
    t.assert_eq_int("bfs starts at a", bfs_order.get(0), a)

    Array(Int): dfs_order = g.dfs(a)
    t.assert_eq_int("dfs visits 3 connected vertices", dfs_order.len(), 3)
    t.assert_eq_int("dfs starts at a", dfs_order.get(0), a)

    # d is isolated — bfs/dfs from d visits only itself
    Array(Int): bfs_d = g.bfs(d)
    t.assert_eq_int("bfs from isolated vertex visits only itself", bfs_d.len(), 1)

    # directed graph — no auto reverse edge
    Graph(Int, Int): dg = Graph(directed: true, vertex_data: [], adj_to: [], adj_weight: [])
    Int: x = dg.add_vertex(100)
    Int: y = dg.add_vertex(200)
    dg.add_edge(x, y, 1)
    t.assert_true("directed: x has edge to y", dg.has_edge(x, y))
    t.assert_false("directed: y has no edge to x", dg.has_edge(y, x))

    # larger graph: chain of 100 vertices, exercises repeated append_adj
    # (get-mutate-writeback on Array(Array(Int))) at scale
    Graph(Int, Int): chain = Graph(directed: false, vertex_data: [], adj_to: [], adj_weight: [])
    Int: i = 0
    loop
        match i >= 100
            true => break
            false => ()
        chain.add_vertex(i)
        i = i + 1
    i = 0
    loop
        match i >= 99
            true => break
            false => ()
        chain.add_edge(i, i + 1, 1)
        i = i + 1
    t.assert_eq_int("chain vertex count", chain.vertex_count(), 100)
    Array(Int): chain_bfs = chain.bfs(0)
    t.assert_eq_int("chain bfs visits all 100", chain_bfs.len(), 100)
    t.assert_eq_int("chain bfs order[0]", chain_bfs.get(0), 0)
    t.assert_eq_int("chain bfs order[99]", chain_bfs.get(99), 99)
    Array(Int): chain_dfs = chain.dfs(0)
    t.assert_eq_int("chain dfs visits all 100", chain_dfs.len(), 100)

    t.print_summary("core.datatype.Graph")
    return t.failed
