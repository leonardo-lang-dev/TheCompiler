# sdk_array_bounds_test.leo — Array(T)'s three user-facing indexed-access
# forms (`.get(i)`, `.set(i, v)`, `arr[i]`) must raise catchable `exception
# IndexOutOfBounds` for an out-of-range index, exactly the contract
# docs/leonardo-spec.md's error-handling table already documented ("Index
# out of range (bug)" -> `exception IndexOutOfBounds`). Before this fix,
# all three compiled to a raw unchecked `getelementptr` + load/store with
# no bounds check at all — a genuine out-of-bounds memory access
# (confirmed with a live repro: `arr.get(999999999999)` on a 3-element
# array segfaulted the process outright, SIGSEGV, no diagnostic,
# uncatchable). See docs/status.md for the full root-cause writeup.

module tests.sdk_array_bounds_test

import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── in-bounds access on all three forms is unaffected ───────────────
    Array(Int): arr = [10, 20, 30]
    t.assert_eq_int("get() in-bounds", arr.get(1), 20)
    t.assert_eq_int("[] in-bounds", arr[2], 30)
    arr.set(0, 99)
    t.assert_eq_int("set() in-bounds, then get()", arr.get(0), 99)

    # ── get() past the end raises IndexOutOfBounds, catchable ───────────
    Bool: get_caught = false
    Array(Int): a1 = [1, 2, 3]
    try
        Int: v = a1.get(999999999999)
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        get_caught = true
    t.assert_true("get() way past the end is caught as IndexOutOfBounds", get_caught)

    # ── get() with a negative index raises too, not just "too large" ────
    Bool: get_neg_caught = false
    Array(Int): a2 = [1, 2, 3]
    try
        Int: v = a2.get(-1)
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        get_neg_caught = true
    t.assert_true("get() with a negative index is caught as IndexOutOfBounds", get_neg_caught)

    # ── set() past the end raises too (the write path, not just read) ───
    Bool: set_caught = false
    Array(Int): a3 = [1, 2, 3]
    try
        a3.set(50, 7)
    catch IndexOutOfBounds(msg: String)
        set_caught = true
    t.assert_true("set() past the end is caught as IndexOutOfBounds", set_caught)

    # ── [] indexing past the end raises too (Expr::Index, separate
    # codegen path from the .get()/.set() method calls above) ───────────
    Bool: bracket_caught = false
    Array(Int): a4 = [1, 2, 3]
    try
        Int: v = a4[50]
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        bracket_caught = true
    t.assert_true("[] past the end is caught as IndexOutOfBounds", bracket_caught)

    # ── a small (still out-of-range) index is caught too, not just an
    # absurdly large one — proves the check is a real length compare, not
    # a coincidental crash on a wild-pointer-sized offset ───────────────
    Bool: small_oob_caught = false
    Array(Int): a5 = [1, 2, 3]
    try
        Int: v = a5.get(3)
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        small_oob_caught = true
    t.assert_true("get() at exactly len() (one past the end) is caught", small_oob_caught)

    # ── String.byte_at() gets the identical treatment — same fix, same
    # exception, same "unchecked -> checked" history (see docs/status.md)
    String: s = "hello"
    t.assert_eq_int("byte_at() in-bounds", s.byte_at(1), 101)

    Bool: byte_caught = false
    try
        Int: v = s.byte_at(999)
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        byte_caught = true
    t.assert_true("byte_at() past the end is caught as IndexOutOfBounds", byte_caught)

    Bool: byte_neg_caught = false
    try
        Int: v = s.byte_at(-5)
        v = v + 0
    catch IndexOutOfBounds(msg: String)
        byte_neg_caught = true
    t.assert_true("byte_at() with a negative index is caught as IndexOutOfBounds", byte_neg_caught)

    t.print_summary("Array(T)/.get()/.set()/[]/String.byte_at() bounds checking -> catchable IndexOutOfBounds")
    return t.failed
