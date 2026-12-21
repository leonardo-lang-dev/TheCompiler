# core.datatype.LRUCache(K, V) — bounded LRU cache, written in Leonardo.
#
# Self-contained: does NOT build on core.datatype.HashMap, because
# HashMap itself still has no remove() (see its own header) and an LRU
# cache fundamentally needs to evict — removal is the whole point. So
# this module has its own copy of HashMap/Set's dense-array + sparse
# open-addressing + tombstone-removal layout (see Set(T)'s header for
# the full tombstone/grow rationale — identical here), plus a plain
# `order: Array(K)` tracking recency (oldest at the front, freshest at
# the back).
#
# Recency bookkeeping (`touch`/eviction) is O(n) — a linear scan +
# manual array rebuild to move/drop a key in `order` — the same
# O(n)-per-mutation trade-off SortedArray's insert/remove already makes
# in this SDK, and perfectly fine for the capacities an LRU cache is
# actually sized for (this is a bounded structure by definition).
# get()/put()/contains() lookups themselves stay O(1) amortized via the
# hash table.
#
# `hasher` MUST be an inline lambda literal (see HashMap(K, V)'s header
# for why a bare named-function reference crashes on first use).
#
# Build one via LRUCache(hasher: fn(k) => ..., index:
# core.datatype.HashMap.empty_index(16), keys: [], vals: [], live: [],
# order: [], count: 0, used: 0, cap: 16, capacity: <max entries>).
module core.datatype.LRUCache

import core.datatype.HashMap

public interface LRUCache(K, V)
    fn(K) -> Int: hasher
    Array(Int):   index
    Array(K):     keys
    Array(V):     vals
    Array(Bool):  live
    Array(K):     order
    Int:          count
    Int:          used
    Int:          cap
    Int:          capacity

    public sync fn len() -> Int
        return count

    public sync fn is_empty() -> Bool
        return count == 0

    public sync fn contains(k: K) -> Bool
        return slot_of(k) >= 0

    # Reading a key counts as a use — moves it to the most-recently-used end.
    public sync fn get(k: K) -> Option(V)
        Int: s = slot_of(k)
        match s < 0
            true => return None
            false => ()
        V: v = vals.get(index.get(s))
        touch(k)
        return Some(v)

    # Like get(), but doesn't affect recency — for inspection only.
    public sync fn peek(k: K) -> Option(V)
        Int: s = slot_of(k)
        match s < 0
            true  => return None
            false => return Some(vals.get(index.get(s)))

    public sync fn put(k: K, v: V) -> ()
        Int: s = slot_of(k)
        match s >= 0
            true =>
                vals.set(index.get(s), v)
                touch(k)
                return ()
            false => ()
        match count >= capacity
            true => evict_lru()
            false => ()
        match (used + 1) * 4 >= cap * 3
            true => grow()
            false => ()
        Int: ins = insert_slot_of(k)
        Int: was = index.get(ins)
        match was == (0 - 1)
            true =>
                used = used + 1
            false => ()
        keys.append(k)
        vals.append(v)
        live.append(true)
        index.set(ins, keys.len() - 1)
        order.append(k)
        count = count + 1
        return ()

    # Explicit removal, outside the normal eviction path.
    public sync fn remove(k: K) -> Bool
        match remove_internal(k)
            true =>
                drop_from_order(k)
                return true
            false => return false

    public sync fn clear() -> ()
        index = core.datatype.HashMap.empty_index(16)
        keys = []
        vals = []
        live = []
        order = []
        count = 0
        used = 0
        cap = 16
        return ()

    # Oldest-first snapshot of the recency order.
    public sync fn keys_by_recency() -> Array(K)
        return order.slice(0)

    # ── internals ────────────────────────────────────────────────────────

    sync fn slot_of(k: K) -> Int
        Int: mask = cap - 1
        Int: s = hasher(k) & mask
        loop
            Int: e = index.get(s)
            match e == (0 - 1)
                true => return 0 - 1
                false => ()
            match e >= 0 and keys.get(e) == k
                true  => return s
                false =>
                    s = (s + 1) & mask

    sync fn insert_slot_of(k: K) -> Int
        Int: mask = cap - 1
        Int: s = hasher(k) & mask
        Int: first_tomb = 0 - 1
        loop
            Int: e = index.get(s)
            match e == (0 - 1)
                true =>
                    match first_tomb >= 0
                        true  => return first_tomb
                        false => return s
                false =>
                    match e == (0 - 2)
                        true =>
                            match first_tomb < 0
                                true  =>
                                    first_tomb = s
                                false => ()
                            s = (s + 1) & mask
                        false =>
                            s = (s + 1) & mask
        return 0 - 1

    sync fn remove_internal(k: K) -> Bool
        Int: s = slot_of(k)
        match s < 0
            true => return false
            false => ()
        Int: pos = index.get(s)
        live.set(pos, false)
        index.set(s, 0 - 2)
        count = count - 1
        return true

    # Moves k to the freshest end of `order` (dropping any prior
    # occurrence first) — O(n) rebuild, see module header.
    sync fn touch(k: K) -> ()
        drop_from_order(k)
        order.append(k)
        return ()

    sync fn drop_from_order(k: K) -> ()
        Int: n = order.len()
        Array(K): result = Array.with_capacity(n)
        Int: i = 0
        loop
            match i >= n
                true => break
                false =>
                    match order.get(i) == k
                        true  => ()
                        false => result.append(order.get(i))
                    i = i + 1
        order = result
        return ()

    # Manual rebuild rather than `order.slice(1)`: a slice() view left
    # assigned back into `order` permanently pins its buffer's refcount
    # above 1 (the old handle is never freed on field reassignment — see
    # the leak-on-field-reassignment note elsewhere in this SDK), so any
    # LATER `order.append()` (from touch()/put()) would find `order`
    # looking permanently "shared" and trip the runtime's concurrent-
    # mutation guard (LEO_EXC_CONCURRENT_ARRAY_MUTATION, raised as a
    # SIGILL trap) — confirmed the hard way while building this module.
    sync fn evict_lru() -> ()
        match order.len() == 0
            true => return ()
            false => ()
        K: victim = order.get(0)
        Int: n = order.len()
        Array(K): result = Array.with_capacity(n - 1)
        Int: i = 1
        loop
            match i >= n
                true => break
                false =>
                    result.append(order.get(i))
                    i = i + 1
        order = result
        remove_internal(victim)
        return ()

    # Doubles the index and rehashes every LIVE entry into fresh, dense
    # keys/vals/live arrays — the one place tombstones and dead entries
    # are actually reclaimed (see Set(T)'s header for the same rationale).
    sync fn grow() -> ()
        Int: newcap = cap * 2
        Array(K): old_keys = keys
        Array(V): old_vals = vals
        Array(Bool): old_live = live
        Int: old_n = old_keys.len()
        index = core.datatype.HashMap.empty_index(newcap)
        keys = []
        vals = []
        live = []
        cap = newcap
        used = 0
        Int: i = 0
        loop
            match i >= old_n
                true => break
                false =>
                    match old_live.get(i)
                        true =>
                            Int: ins = insert_slot_of(old_keys.get(i))
                            index.set(ins, keys.len())
                            keys.append(old_keys.get(i))
                            vals.append(old_vals.get(i))
                            live.append(true)
                            used = used + 1
                        false => ()
                    i = i + 1
        return ()
