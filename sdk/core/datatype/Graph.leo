# core.datatype.Graph(V, E) — adjacency-list graph, written in Leonardo.
#
# Vertices are dense Int ids (0..vertex_count()-1); `vertex_data` attaches
# arbitrary data of type V to each one. `adj_to`/`adj_weight` are
# Array(Array(...)) — one neighbor-id list and one parallel weight list
# per vertex — giving O(degree) neighbor lookups rather than an O(E)
# edge-list scan. `directed` picks whether add_edge() also adds the
# reverse edge.
#
# bfs()/dfs() both use a "virtual" queue/stack: a plain Array(Int) that
# only ever grows via .append(), paired with a cursor (`head` for BFS,
# `top` for DFS) instead of ever shrinking the array. This keeps both
# O(V + E) instead of paying an O(n) rebuild per pop — and, just as
# importantly, sidesteps the .slice()-then-mutate bug documented in
# Deque(T)'s header (a shared view reassigned into a field that's
# mutated again later permanently trips the runtime's concurrent-
# mutation guard): the backing array here is never sliced, only ever
# appended to and read by index.
#
# DFS's `top` must be recomputed as `stack.len() - 1` after every push,
# not incremented — a first attempt that did `top = top + 1` undercounted
# whenever a push followed a pop, since popping is virtual (the array
# never shrinks) but pushing always lands at the true physical end of
# the array, past whatever stale entries earlier pops left behind. BFS's
# `head` doesn't have this problem: it only ever advances forward past
# entries it has already dequeued, and enqueuing always appends past the
# full physical length regardless — there's no interleaved
# push-after-pop-into-reclaimed-space the way a stack has.
module core.datatype.Graph

public interface Graph(V, E)
    Bool:                directed
    Array(V):            vertex_data
    Array(Array(Int)):   adj_to
    Array(Array(E)):     adj_weight

    public sync fn vertex_count() -> Int
        return vertex_data.len()

    public sync fn add_vertex(data: V) -> Int
        vertex_data.append(data)
        adj_to.append([])
        adj_weight.append([])
        return vertex_data.len() - 1

    public sync fn vertex_data_of(v: Int) -> V
        return vertex_data.get(v)

    public sync fn degree(v: Int) -> Int
        return adj_to.get(v).len()

    public sync fn neighbors(v: Int) -> Array(Int)
        return adj_to.get(v).slice(0)

    public sync fn add_edge(from: Int, to: Int, weight: E) -> ()
        append_adj(from, to, weight)
        match directed
            true  => ()
            false => append_adj(to, from, weight)
        return ()

    public sync fn has_edge(from: Int, to: Int) -> Bool
        Array(Int): to_list = adj_to.get(from)
        Int: i = 0
        Int: n = to_list.len()
        loop
            match i >= n
                true  => return false
                false => ()
            match to_list.get(i) == to
                true  => return true
                false => ()
            i = i + 1

    public sync fn edge_weight(from: Int, to: Int) -> Option(E)
        Array(Int): to_list = adj_to.get(from)
        Array(E): w_list = adj_weight.get(from)
        Int: i = 0
        Int: n = to_list.len()
        loop
            match i >= n
                true  => return None
                false => ()
            match to_list.get(i) == to
                true  => return Some(w_list.get(i))
                false => ()
            i = i + 1

    # Breadth-first visit order starting at `src`.
    public sync fn bfs(src: Int) -> Array(Int)
        Array(Bool): visited = fill_false(vertex_data.len())
        Array(Int): order = []
        Array(Int): queue = [src]
        visited.set(src, true)
        Int: head = 0
        loop
            match head >= queue.len()
                true => break
                false =>
                    Int: u = queue.get(head)
                    head = head + 1
                    order.append(u)
                    Array(Int): nbrs = adj_to.get(u)
                    Int: i = 0
                    Int: m = nbrs.len()
                    loop
                        match i >= m
                            true => break
                            false =>
                                Int: w = nbrs.get(i)
                                match visited.get(w)
                                    true  => ()
                                    false =>
                                        visited.set(w, true)
                                        queue.append(w)
                                i = i + 1
        return order

    # Depth-first visit order starting at `src`.
    public sync fn dfs(src: Int) -> Array(Int)
        Array(Bool): visited = fill_false(vertex_data.len())
        Array(Int): order = []
        Array(Int): stack = [src]
        Int: top = 0
        loop
            match top < 0
                true => break
                false =>
                    Int: u = stack.get(top)
                    top = top - 1
                    match visited.get(u)
                        true => ()
                        false =>
                            visited.set(u, true)
                            order.append(u)
                            Array(Int): nbrs = adj_to.get(u)
                            Int: i = nbrs.len() - 1
                            loop
                                match i < 0
                                    true => break
                                    false =>
                                        match visited.get(nbrs.get(i))
                                            true  => ()
                                            false =>
                                                stack.append(nbrs.get(i))
                                                top = stack.len() - 1
                                        i = i - 1
        return order

    # ── internals ────────────────────────────────────────────────────────

    sync fn append_adj(from: Int, to: Int, weight: E) -> ()
        Array(Int): to_list = adj_to.get(from)
        to_list.append(to)
        adj_to.set(from, to_list)
        Array(E): w_list = adj_weight.get(from)
        w_list.append(weight)
        adj_weight.set(from, w_list)
        return ()

    sync fn fill_false(n: Int) -> Array(Bool)
        Array(Bool): result = Array.with_capacity(n)
        Int: i = 0
        loop
            match i >= n
                true => break
                false =>
                    result.append(false)
                    i = i + 1
        return result
