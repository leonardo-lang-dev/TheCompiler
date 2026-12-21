module tests.sdk_bloomfilter_test

import crypto.hashing
import core.datatype.BloomFilter
import core.testing

sync fn new_filter(m: Int, k: Int) -> BloomFilter(Int)
    Array(Bool): bits = Array.with_capacity(m)
    Int: i = 0
    loop
        match i >= m
            true => break
            false => ()
        bits.append(false)
        i = i + 1
    return BloomFilter(hasher: fn(x) => crypto.hashing.hash_int(x), bits: bits, m: m, k: k)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    BloomFilter(Int): bf = new_filter(1024, 4)
    t.assert_eq_float("empty load_factor", bf.load_factor(), 0.0, 0.0001)
    t.assert_false("might_contain on empty", bf.might_contain(42))

    bf.add(1)
    bf.add(2)
    bf.add(3)
    t.assert_true("might_contain 1", bf.might_contain(1))
    t.assert_true("might_contain 2", bf.might_contain(2))
    t.assert_true("might_contain 3", bf.might_contain(3))
    # no false negatives: every added item must always report present.

    Int: i = 0
    loop
        match i >= 100
            true => break
            false => ()
        bf.add(i)
        i = i + 1
    Bool: no_false_negatives = true
    i = 0
    loop
        match i >= 100
            true => break
            false => ()
        match bf.might_contain(i)
            true => ()
            false =>
                no_false_negatives = false
        i = i + 1
    t.assert_true("no false negatives across 100 adds", no_false_negatives)

    t.assert_true("load_factor increased", bf.load_factor() > 0.0)

    bf.clear()
    t.assert_eq_float("load_factor after clear", bf.load_factor(), 0.0, 0.0001)
    t.assert_false("might_contain 1 after clear", bf.might_contain(1))

    # sizing helpers
    Int: bits_needed = core.datatype.BloomFilter.recommended_bits(1000, 0.01)
    t.assert_true("recommended_bits is positive", bits_needed > 0)
    Int: hashes_needed = core.datatype.BloomFilter.recommended_hashes(1000, bits_needed)
    t.assert_true("recommended_hashes is at least 1", hashes_needed >= 1)

    t.print_summary("core.datatype.BloomFilter")
    return t.failed
