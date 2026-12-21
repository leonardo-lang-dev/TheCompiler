module tests.sdk_binaryindex_test

import core.datatype.BinaryIndex
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    BinaryIndex: bi = core.datatype.BinaryIndex.build([1, 2, 3, 4, 5])
    t.assert_eq_int("len", bi.len(), 5)
    t.assert_eq_int("prefix_sum(0)", bi.prefix_sum(0), 1)
    t.assert_eq_int("prefix_sum(4)", bi.prefix_sum(4), 15)
    t.assert_eq_int("prefix_sum(-1) empty range", bi.prefix_sum(-1), 0)
    t.assert_eq_int("range_sum(1,3)", bi.range_sum(1, 3), 2 + 3 + 4)
    t.assert_eq_int("range_sum(0,0)", bi.range_sum(0, 0), 1)
    t.assert_eq_int("range_sum hi<lo", bi.range_sum(3, 1), 0)

    t.assert_eq_int("get(0)", bi.get(0), 1)
    t.assert_eq_int("get(2)", bi.get(2), 3)
    t.assert_eq_int("get(4)", bi.get(4), 5)

    bi.add(2, 10)
    t.assert_eq_int("get(2) after add", bi.get(2), 13)
    t.assert_eq_int("prefix_sum(4) after add", bi.prefix_sum(4), 25)

    bi.set(0, 100)
    t.assert_eq_int("get(0) after set", bi.get(0), 100)
    t.assert_eq_int("prefix_sum(0) after set", bi.prefix_sum(0), 100)

    bi.add(4, -5)
    t.assert_eq_int("get(4) after negative add", bi.get(4), 0)

    # empty build
    BinaryIndex: empty = core.datatype.BinaryIndex.build([])
    t.assert_eq_int("empty len", empty.len(), 0)
    t.assert_eq_int("empty prefix_sum", empty.prefix_sum(0), 0)

    # single element
    BinaryIndex: single = core.datatype.BinaryIndex.build([42])
    t.assert_eq_int("single get(0)", single.get(0), 42)
    single.add(0, 8)
    t.assert_eq_int("single after add", single.get(0), 50)

    # larger structure — verify every prefix sum against a manual running total
    Array(Int): vals = [3, 1, 4, 1, 5, 9, 2, 6, 5, 3, 5]
    BinaryIndex: big = core.datatype.BinaryIndex.build(vals)
    Int: running = 0
    Int: i = 0
    Bool: all_ok = true
    loop
        match i >= vals.len()
            true => break
            false => ()
        running = running + vals.get(i)
        match big.prefix_sum(i) == running
            true => ()
            false =>
                all_ok = false
        i = i + 1
    t.assert_true("all prefix sums match running total", all_ok)

    t.print_summary("core.datatype.BinaryIndex")
    return t.failed
