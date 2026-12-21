module tests.sdk_set_test

import crypto.hashing
import core.datatype.HashMap
import core.datatype.Set
import core.testing

sync fn new_int_set() -> Set(Int)
    return Set(hasher: fn(x) => crypto.hashing.hash_int(x), index: core.datatype.HashMap.empty_index(16), items: [], live: [], count: 0, used: 0, cap: 16)

sync fn contains_val(arr: Array(Int), v: Int) -> Bool
    Int: i = 0
    Int: n = arr.len()
    loop
        match i >= n
            true => return false
            false => ()
        match arr.get(i) == v
            true => return true
            false => ()
        i = i + 1

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Set(Int): s = new_int_set()
    t.assert_true("new is empty", s.is_empty())
    t.assert_eq_int("new len", s.len(), 0)
    t.assert_false("contains on empty", s.contains(1))

    t.assert_true("add 1 is new", s.add(1))
    t.assert_true("add 2 is new", s.add(2))
    t.assert_true("add 3 is new", s.add(3))
    t.assert_false("add 1 again is not new", s.add(1))
    t.assert_eq_int("len after adds", s.len(), 3)
    t.assert_true("contains 1", s.contains(1))
    t.assert_false("contains 99", s.contains(99))

    t.assert_true("remove 2", s.remove(2))
    t.assert_false("remove 2 again returns false", s.remove(2))
    t.assert_eq_int("len after remove", s.len(), 2)
    t.assert_false("contains 2 after remove", s.contains(2))

    # re-add after removal (tombstone reuse path)
    t.assert_true("re-add 2 after removal", s.add(2))
    t.assert_eq_int("len after re-add", s.len(), 3)
    t.assert_true("contains 2 after re-add", s.contains(2))

    # force growth
    Int: i = 0
    loop
        match i >= 100
            true => break
            false => ()
        s.add(i * 7)
        i = i + 1
    t.assert_true("still contains 1 after growth", s.contains(1))

    Array(Int): snapshot = s.to_array()
    t.assert_eq_int("to_array len matches", snapshot.len(), s.len())

    s.clear()
    t.assert_true("cleared is empty", s.is_empty())
    t.assert_false("contains 1 after clear", s.contains(1))

    # set algebra
    Set(Int): a = new_int_set()
    a.add(1)
    a.add(2)
    a.add(3)
    Array(Int): b = [2, 3, 4]

    Array(Int): u = a.union(b)
    t.assert_eq_int("union size", u.len(), 4)
    t.assert_true("union contains 1", contains_val(u, 1))
    t.assert_true("union contains 4", contains_val(u, 4))

    Array(Int): inter = a.intersection(b)
    t.assert_eq_int("intersection size", inter.len(), 2)
    t.assert_true("intersection contains 2", contains_val(inter, 2))
    t.assert_false("intersection does not contain 1", contains_val(inter, 1))

    Array(Int): diff = a.difference(b)
    t.assert_eq_int("difference size", diff.len(), 1)
    t.assert_true("difference contains 1", contains_val(diff, 1))
    t.assert_false("difference does not contain 2", contains_val(diff, 2))

    t.print_summary("core.datatype.Set")
    return t.failed
