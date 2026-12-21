module tests.sdk_hashmap_test

import crypto.hashing
import core.datatype.HashMap
import core.testing

sync fn new_int_map() -> HashMap(Int, Int)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

sync fn new_str_map() -> HashMap(String, Int)
    return HashMap(hasher: fn(k) => crypto.hashing.hash_str(k), index: core.datatype.HashMap.empty_index(16), keys: [], vals: [], count: 0, cap: 16)

sync fn unwrap_or(o: Option(Int), d: Int) -> Int
    match o
        Some(v: Int) => v
        None => d

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    HashMap(Int, Int): m = new_int_map()
    t.assert_eq_int("new len", m.len(), 0)
    t.assert_false("has on empty", m.has(1))
    match m.get(1)
        Some(v: Int) => t.assert_true("get on empty should be None", false)
        None => t.assert_true("get on empty correctly None", true)

    m.set(1, 100)
    m.set(2, 200)
    m.set(3, 300)
    t.assert_eq_int("len after 3 sets", m.len(), 3)
    t.assert_true("has 1", m.has(1))
    t.assert_false("has 4", m.has(4))
    t.assert_eq_int("get 1", unwrap_or(m.get(1), -1), 100)
    t.assert_eq_int("get 2", unwrap_or(m.get(2), -1), 200)

    # overwrite
    m.set(2, 999)
    t.assert_eq_int("len unchanged after overwrite", m.len(), 3)
    t.assert_eq_int("get after overwrite", unwrap_or(m.get(2), -1), 999)

    # force growth: 1000 keys against an initial cap of 16
    Int: i = 0
    loop
        match i >= 1000
            true => break
            false => ()
        m.set(i * 3, i)
        i = i + 1
    t.assert_eq_int("len after 1000 inserts (key 3 collides with earlier set)", m.len(), 1002)

    Bool: all_hit = true
    i = 0
    loop
        match i >= 1000
            true => break
            false => ()
        match unwrap_or(m.get(i * 3), -999999) == i
            true => ()
            false =>
                all_hit = false
        i = i + 1
    t.assert_true("all 1000 keys retrievable after growth", all_hit)
    t.assert_false("nonexistent key after growth", m.has(3001))

    # key_list/value_list are independent copies (.copy(), not a shared
    # view) — safe to hold across later mutation, unlike a shared-view
    # accessor would be.
    Array(Int): klist = m.key_list()
    Array(Int): vlist = m.value_list()
    t.assert_eq_int("key_list len", klist.len(), m.len())
    t.assert_eq_int("value_list len", vlist.len(), m.len())
    m.set(999999, 12345)
    t.assert_eq_int("key_list snapshot unaffected by later set", klist.len(), 1002)
    t.assert_eq_int("map len grew after set", m.len(), 1003)
    t.assert_eq_int("new key retrievable", unwrap_or(m.get(999999), -1), 12345)

    # ── string keys ──────────────────────────────────────────────────────────
    HashMap(String, Int): wc = new_str_map()
    Array(String): words = ["la", "donna", "e", "mobile", "la", "donna", "la"]
    Int: w = 0
    loop
        match w >= words.len()
            true => break
            false => ()
        String: word = words.get(w)
        Int: c = unwrap_or(wc.get(word), 0)
        wc.set(word, c + 1)
        w = w + 1
    t.assert_eq_int("distinct word count", wc.len(), 4)
    t.assert_eq_int("count of 'la'", unwrap_or(wc.get("la"), -1), 3)
    t.assert_eq_int("count of 'donna'", unwrap_or(wc.get("donna"), -1), 2)
    t.assert_eq_int("count of 'e'", unwrap_or(wc.get("e"), -1), 1)
    match wc.get("uomo")
        Some(x: Int) => t.assert_true("uomo should be absent", false)
        None => t.assert_true("uomo correctly absent", true)

    # ── remove() ─────────────────────────────────────────────────────────────
    HashMap(Int, Int): rm = new_int_map()
    t.assert_false("remove on empty map returns false", rm.remove(1))

    rm.set(1, 10)
    rm.set(2, 20)
    rm.set(3, 30)
    t.assert_true("remove existing key returns true", rm.remove(2))
    t.assert_eq_int("len after remove", rm.len(), 2)
    t.assert_false("has() false after remove", rm.has(2))
    match rm.get(2)
        Some(x: Int) => t.assert_true("get() None after remove", false)
        None => t.assert_true("get() None after remove", true)
    t.assert_true("sibling key 1 still present after remove", rm.has(1))
    t.assert_eq_int("sibling key 1 still correct value", unwrap_or(rm.get(1), -1), 10)
    t.assert_true("sibling key 3 still present after remove", rm.has(3))
    t.assert_eq_int("sibling key 3 still correct value", unwrap_or(rm.get(3), -1), 30)
    t.assert_false("removing already-removed key returns false", rm.remove(2))
    t.assert_eq_int("len unchanged after removing already-removed key", rm.len(), 2)

    # Tombstone reuse: re-inserting a removed key must work cleanly, not
    # silently create a second live entry for the same key.
    rm.set(2, 999)
    t.assert_eq_int("len after re-insert of removed key", rm.len(), 3)
    t.assert_eq_int("re-inserted key has the new value", unwrap_or(rm.get(2), -1), 999)

    # Stress: insert 300, remove every 3rd, verify all survivors are
    # still correctly retrievable (exercises the swap-with-last dense-
    # array compaction and moved-entry index repoint across many
    # operations) and all removed keys correctly report absent (exercises
    # slot_of's tombstone-skip probing — with 300 keys against this
    # table's growth-triggered capacity, some of these removals are
    # certain to land on shared probe chains regardless of the exact
    # values hash_int happens to produce).
    HashMap(Int, Int): stress = new_int_map()
    Int: si = 0
    loop
        match si >= 300
            true => break
            false => ()
        stress.set(si, si * 7)
        si = si + 1
    Int: removed_count = 0
    si = 0
    loop
        match si >= 300
            true => break
            false => ()
        match si % 3 == 0
            true =>
                match stress.remove(si)
                    true =>
                        removed_count = removed_count + 1
                    false => ()
            false => ()
        si = si + 1
    t.assert_eq_int("stress: removed exactly every 3rd of 300", removed_count, 100)
    t.assert_eq_int("stress: len after removing 100 of 300", stress.len(), 200)
    Bool: stress_ok = true
    si = 0
    loop
        match si >= 300
            true => break
            false => ()
        match si % 3 == 0
            true =>
                match stress.has(si)
                    true =>
                        stress_ok = false
                    false => ()
            false =>
                match unwrap_or(stress.get(si), 0 - 999999) == si * 7
                    true => ()
                    false =>
                        stress_ok = false
        si = si + 1
    t.assert_true("stress: all survivors correct, all removed keys absent", stress_ok)

    # ── remove() with string keys ────────────────────────────────────────────
    HashMap(String, Int): rms = new_str_map()
    rms.set("alpha", 1)
    rms.set("beta", 2)
    rms.set("gamma", 3)
    t.assert_true("remove string key", rms.remove("beta"))
    t.assert_eq_int("len after string remove", rms.len(), 2)
    t.assert_false("has false for removed string key", rms.has("beta"))
    t.assert_true("sibling string key alpha still present", rms.has("alpha"))
    t.assert_true("sibling string key gamma still present", rms.has("gamma"))

    t.print_summary("core.datatype.HashMap")
    return t.failed
