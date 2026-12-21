# core.datatype.SortedArray(T) — an array that stays sorted on insert.
#
# Generic over T via a comparator lambda (same pattern HashMap(K, V) uses
# for its hasher: fn(T, T) -> Int, negative/zero/positive like C's strcmp),
# so this module never needs to know how to order T itself.
#
# insert()/remove() are O(n): they rebuild the backing array via a manual
# get()/append() loop rather than items.slice()+.concat() — concatenating a
# view sliced from `items` while `items` itself still holds the live
# reference trips the runtime's shared-buffer mutation guard
# (LEO_EXC_CONCURRENT_ARRAY_MUTATION in leo_array_concat/leo_array_prepend,
# see docs/status.md). The manual rebuild sidesteps it and works for any T,
# including interface/type element types .copy() can't clone.
#
# This is the classic sorted-array trade-off: O(log n) search (binary
# search via lower_bound) and dense, cache-friendly, low-overhead storage,
# in exchange for O(n) insert/remove — the opposite trade a balanced tree
# makes. Build one via SortedArray(cmp, []) and repeated insert().
#
# `cmp` MUST be an inline lambda literal, e.g.
# SortedArray(fn(a: Int, b: Int) => a - b, []) — NOT a bare reference to a
# top-level fn (SortedArray(my_cmp_fn, [])). A named function passed as a
# value isn't wrapped into the same closure descriptor a lambda literal
# produces, so the thunk mechanism that invokes `cmp` reads garbage and
# crashes on the first comparison (confirmed independently of this module
# — see docs/status.md). HashMap(K, V)'s own `hasher` field has always
# only been exercised with an inline lambda for the same reason.
module core.datatype.SortedArray

public interface SortedArray(T)
    fn(T, T) -> Int: cmp
    Array(T):        items

    public sync fn len() -> Int
        return items.len()

    public sync fn is_empty() -> Bool
        return items.len() == 0

    public sync fn get(i: Int) -> T
        return items.get(i)

    # Shared read-only view — cheap (no copy), but structurally mutating it
    # (e.g. .append()) while this SortedArray is still alive will correctly
    # raise rather than silently corrupt either side (see module header).
    public sync fn to_array() -> Array(T)
        return items.slice(0)

    public sync fn min() -> Option(T)
        match items.len() == 0
            true  => return None
            false => return Some(items.get(0))

    public sync fn max() -> Option(T)
        Int: n = items.len()
        match n == 0
            true  => return None
            false => return Some(items.get(n - 1))

    # Leftmost position where `v` could be inserted without breaking order —
    # the first index whose element is not < v. Doubles as both insert()'s
    # splice point and contains()/index_of()'s search.
    sync fn lower_bound(v: T) -> Int
        Int: lo = 0
        Int: hi = items.len()
        loop
            match lo >= hi
                true => return lo
                false => ()
            Int: mid = (lo + hi) / 2
            match cmp(items.get(mid), v) < 0
                true  =>
                    lo = mid + 1
                false =>
                    hi = mid

    public sync fn contains(v: T) -> Bool
        Int: pos = lower_bound(v)
        match pos >= items.len()
            true  => return false
            false => return cmp(items.get(pos), v) == 0

    public sync fn index_of(v: T) -> Option(Int)
        Int: pos = lower_bound(v)
        match pos >= items.len()
            true  => return None
            false =>
                match cmp(items.get(pos), v) == 0
                    true  => return Some(pos)
                    false => return None

    public sync fn insert(v: T) -> ()
        Int: pos = lower_bound(v)
        Int: n = items.len()
        Array(T): result = Array.with_capacity(n + 1)
        Int: i = 0
        loop
            match i >= pos
                true => break
                false => ()
            result.append(items.get(i))
            i = i + 1
        result.append(v)
        loop
            match i >= n
                true => break
                false => ()
            result.append(items.get(i))
            i = i + 1
        items = result
        return ()

    public sync fn remove(v: T) -> Bool
        match index_of(v)
            None => return false
            Some(pos: Int) =>
                Int: n = items.len()
                Array(T): result = Array.with_capacity(n - 1)
                Int: i = 0
                loop
                    match i >= n
                        true  => break
                        false => ()
                    match i == pos
                        true  => ()
                        false => result.append(items.get(i))
                    i = i + 1
                items = result
                return true

    public sync fn clear() -> ()
        items = []
        return ()
