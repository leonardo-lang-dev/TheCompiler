# examples/pwa_live_demo/compute.leo — the actual work behind the two
# new REST endpoints (api.leo's `primes`/`sort`). Plain, unmarked
# `public fn`s — no `local`/`sync`, no `import cluster.*` — exactly the
# same convention examples/rest_cluster_demo/service.leo's own
# `count_primes_range` already established: the scheduler, not this
# file, decides whether a given call runs on this node or gets shipped
# to a peer (docs/distributed-scheduler-architecture.md §14). Kept
# SEPARATE from logic.leo on purpose: logic.leo is the one module this
# whole demo hot-deploys, deliberately tiny; these two are ordinary,
# permanent application logic.
module examples.pwa_live_demo.compute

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

public fn count_primes_range(range_start: Int, range_end: Int) -> Int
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

fn swap_ints(arr: Array(Int), i: Int, j: Int) -> ()
    Int: tmp = arr.get(i)
    arr.set(i, arr.get(j))
    arr.set(j, tmp)
    return ()

# Lomuto partition scheme, in place via .get()/.set() -- same technique
# core.datatype.PriorityQueue's own `swap` already uses on Array(T).
fn partition_ints(arr: Array(Int), lo: Int, hi: Int) -> Int
    Int: pivot = arr.get(hi)
    Int: i = lo - 1
    Int: j = lo
    loop
        match j >= hi
            true => break
            false => ()
        match arr.get(j) <= pivot
            true =>
                i = i + 1
                swap_ints(arr, i, j)
            false => ()
        j = j + 1
    swap_ints(arr, i + 1, hi)
    return i + 1

fn quicksort_range(arr: Array(Int), lo: Int, hi: Int) -> ()
    match lo < hi
        true =>
            Int: p = partition_ints(arr, lo, hi)
            quicksort_range(arr, lo, p - 1)
            quicksort_range(arr, p + 1, hi)
        false => ()
    return ()

public fn quicksort_ints(arr: Array(Int)) -> Array(Int)
    quicksort_range(arr, 0, arr.len() - 1)
    return arr
