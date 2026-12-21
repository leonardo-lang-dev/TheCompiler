# core.datatype.BinaryIndex — Fenwick tree (Binary Indexed Tree).
#
# Built from an existing Array(Int) in O(n) via build(); after that, both
# add() (point update, add a delta to one position) and prefix_sum()/
# range_sum() are O(log n). Concrete over Int rather than generic — the
# structure fundamentally needs `+`, and Int sums/counts cover the common
# uses (frequency tables, order statistics, inversion counts); a Float
# variant would be the same code with `+`/`0.0` swapped in, added
# separately if ever needed rather than generalized ahead of a real use.
#
# `tree` is 1-indexed internally (tree.get(0) is unused padding) — the
# standard BIT convention, since the lowest-set-bit trick (i & -i) breaks
# at index 0.
module core.datatype.BinaryIndex

public interface BinaryIndex
    Array(Int): tree
    Int:        n

    public sync fn len() -> Int
        return n

    # Adds delta to the element at position i (0-indexed).
    public sync fn add(i: Int, delta: Int) -> ()
        Int: idx = i + 1
        loop
            match idx > n
                true => return ()
                false => ()
            tree.set(idx, tree.get(idx) + delta)
            idx = idx + (idx & (0 - idx))

    # Sum of elements in [0, i] inclusive (0-indexed). i = -1 is the
    # conventional empty-prefix sum (0), so callers don't need to special-
    # case an empty range themselves. i >= n is clamped to n - 1 (the full
    # array's own prefix sum) rather than left unguarded — a pre-existing
    # latent bug found by Array(T)'s own bounds-check fix (docs/status.md):
    # `idx = i + 1` for i >= n produces an index past `tree`'s real n + 1
    # length, previously a silent out-of-bounds read (often, by luck,
    # returning something plausible) and now a genuine caught
    # IndexOutOfBounds — root-caused here instead of routed around,
    # exactly the class of gap `n = 0` (build([]).prefix_sum(0), the
    # smallest repro) already exercises in
    # tests/sdk_binaryindex_test.leo's own "empty build" section.
    public sync fn prefix_sum(i: Int) -> Int
        match i < 0
            true  => return 0
            false => ()
        Int: clamped = i
        match clamped >= n
            true =>
                clamped = n - 1
            false => ()
        match clamped < 0
            true  => return 0
            false => ()
        Int: idx = clamped + 1
        Int: sum = 0
        loop
            match idx <= 0
                true => return sum
                false => ()
            sum = sum + tree.get(idx)
            idx = idx - (idx & (0 - idx))

    # Sum of elements in [lo, hi] inclusive (0-indexed).
    public sync fn range_sum(lo: Int, hi: Int) -> Int
        match hi < lo
            true  => return 0
            false => return prefix_sum(hi) - prefix_sum(lo - 1)

    public sync fn get(i: Int) -> Int
        return range_sum(i, i)

    # Sets the element at i to an absolute value (reads the current value
    # first and applies the difference via add()).
    public sync fn set(i: Int, value: Int) -> ()
        Int: current = get(i)
        add(i, value - current)
        return ()

# Builds a BinaryIndex from `values` in O(n) — the standard linear-time
# BIT construction (copy values in, then fold each node into its parent),
# rather than n calls to add() (which would be O(n log n)).
public fn build(values: Array(Int)) -> BinaryIndex
    Int: n = values.len()
    Array(Int): tree = Array.with_capacity(n + 1)
    tree.append(0)
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                tree.append(values.get(i))
                i = i + 1
    Int: idx = 1
    loop
        match idx > n
            true => break
            false =>
                Int: parent = idx + (idx & (0 - idx))
                match parent <= n
                    true  => tree.set(parent, tree.get(parent) + tree.get(idx))
                    false => ()
                idx = idx + 1
    return BinaryIndex(tree, n)
