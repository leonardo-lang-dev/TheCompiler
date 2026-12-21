module tests.sdk_lrucache_test

import crypto.hashing
import core.datatype.HashMap
import core.datatype.LRUCache
import core.testing

sync fn new_cache(capacity: Int) -> LRUCache(Int, String)
    return LRUCache(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], live: [], order: [], count: 0, used: 0, cap: 16, capacity: capacity)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    LRUCache(Int, String): c = new_cache(3)
    t.assert_true("new is empty", c.is_empty())
    t.assert_eq_int("new len", c.len(), 0)
    t.assert_false("contains on empty", c.contains(1))
    match c.get(1)
        Some(v: String) => t.assert_true("empty get should be None", false)
        None => t.assert_true("empty get correctly None", true)

    c.put(1, "one")
    c.put(2, "two")
    c.put(3, "three")
    t.assert_eq_int("len after 3 puts", c.len(), 3)
    t.assert_true("contains 1", c.contains(1))
    match c.peek(2)
        Some(v: String) => t.assert_eq_int("peek 2", v.len(), 3)
        None => t.assert_true("peek 2 should be Some", false)

    # capacity 3, all full — putting a 4th evicts the LRU (key 1, since
    # 2 and 3 were touched more recently by the puts above... actually
    # put() itself touches, so order is 1,2,3 — 1 is oldest)
    c.put(4, "four")
    t.assert_eq_int("len stays at capacity after eviction", c.len(), 3)
    t.assert_false("evicted key 1 no longer contained", c.contains(1))
    t.assert_true("key 4 now contained", c.contains(4))

    # get() on 2 should refresh its recency, protecting it from next eviction
    match c.get(2)
        Some(v: String) => t.assert_eq_int("get 2 value", v.len(), 3)
        None => t.assert_true("get 2 should be Some", false)
    c.put(5, "five")
    t.assert_false("key 3 evicted (was LRU after 2 got touched)", c.contains(3))
    t.assert_true("key 2 survived (touched via get)", c.contains(2))
    t.assert_true("key 4 survived", c.contains(4))
    t.assert_true("key 5 present", c.contains(5))

    # explicit remove
    t.assert_true("remove 2", c.remove(2))
    t.assert_false("remove 2 again returns false", c.remove(2))
    t.assert_eq_int("len after explicit remove", c.len(), 2)

    c.clear()
    t.assert_true("cleared is empty", c.is_empty())
    t.assert_false("contains 4 after clear", c.contains(4))

    # force many growth cycles (unbounded capacity so nothing evicts,
    # only grow() fires) — exercises the parallel old_keys/old_vals/old_live
    # rebuild loop repeatedly, the exact shape of the Set(T) grow() UAF.
    LRUCache(Int, String): big = new_cache(100000)
    Int: i = 0
    loop
        match i >= 5000
            true => break
            false => ()
        big.put(i, "v")
        i = i + 1
    t.assert_eq_int("len after 5000 puts, no eviction", big.len(), 5000)
    t.assert_true("still contains key 0 after many grows", big.contains(0))
    t.assert_true("still contains key 4999 after many grows", big.contains(4999))
    match big.peek(2500)
        Some(v: String) => t.assert_eq_int("mid-range key survives growth", v.len(), 1)
        None => t.assert_true("mid-range key should be Some", false)

    t.print_summary("core.datatype.LRUCache")
    return t.failed
