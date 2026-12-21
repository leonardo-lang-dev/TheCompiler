module tests.sdk_sortedarray_test

import core.datatype.SortedArray
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    SortedArray(Int): sa = SortedArray(fn(a: Int, b: Int) => a - b, [])
    t.assert_true("new is empty", sa.is_empty())
    t.assert_eq_int("new len", sa.len(), 0)
    match sa.min()
        Some(v: Int) => t.assert_true("empty min should be None", false)
        None => t.assert_true("empty min correctly None", true)
    match sa.max()
        Some(v: Int) => t.assert_true("empty max should be None", false)
        None => t.assert_true("empty max correctly None", true)

    sa.insert(5)
    sa.insert(1)
    sa.insert(9)
    sa.insert(3)
    sa.insert(7)
    t.assert_eq_int("len after 5 inserts", sa.len(), 5)

    Array(Int): sorted = sa.to_array()
    t.assert_eq_int("sorted[0]", sorted.get(0), 1)
    t.assert_eq_int("sorted[1]", sorted.get(1), 3)
    t.assert_eq_int("sorted[2]", sorted.get(2), 5)
    t.assert_eq_int("sorted[3]", sorted.get(3), 7)
    t.assert_eq_int("sorted[4]", sorted.get(4), 9)

    match sa.min()
        Some(v: Int) => t.assert_eq_int("min", v, 1)
        None => t.assert_true("min should be Some", false)
    match sa.max()
        Some(v: Int) => t.assert_eq_int("max", v, 9)
        None => t.assert_true("max should be Some", false)

    t.assert_true("contains 5", sa.contains(5))
    t.assert_false("contains 6", sa.contains(6))
    t.assert_false("contains below range", sa.contains(0))
    t.assert_false("contains above range", sa.contains(100))

    match sa.index_of(7)
        Some(i: Int) => t.assert_eq_int("index_of 7", i, 3)
        None => t.assert_true("index_of 7 should be Some", false)
    match sa.index_of(6)
        Some(i: Int) => t.assert_true("index_of 6 should be None", false)
        None => t.assert_true("index_of 6 correctly None", true)

    # duplicates: insert stays sorted, duplicate values coexist
    sa.insert(5)
    t.assert_eq_int("len after duplicate insert", sa.len(), 6)
    t.assert_true("contains after duplicate", sa.contains(5))

    t.assert_true("remove existing", sa.remove(5))
    t.assert_eq_int("len after remove", sa.len(), 5)
    t.assert_true("still contains other 5 after removing one", sa.contains(5))
    t.assert_true("remove second 5", sa.remove(5))
    t.assert_false("no more 5 after removing both", sa.contains(5))
    t.assert_false("remove nonexistent returns false", sa.remove(999))

    sa.clear()
    t.assert_true("cleared is empty", sa.is_empty())
    t.assert_eq_int("cleared len", sa.len(), 0)

    # descending order via custom comparator
    SortedArray(Int): desc = SortedArray(fn(a: Int, b: Int) => b - a, [])
    desc.insert(3)
    desc.insert(1)
    desc.insert(5)
    Array(Int): desc_arr = desc.to_array()
    t.assert_eq_int("desc[0]", desc_arr.get(0), 5)
    t.assert_eq_int("desc[1]", desc_arr.get(1), 3)
    t.assert_eq_int("desc[2]", desc_arr.get(2), 1)

    t.print_summary("core.datatype.SortedArray")
    return t.failed
