# sdk_array_set_aliasing_test.leo — Tier 2 catalog item #7: audit
# `Array(T).set(i, v)`'s displaced-element release path
# (`leo_array_disown`/`leo_array_own`, runtime/leo_array.c) for the same
# self-aliasing double-release class the `.concat()` receiver-aliasing fix
# (Tier 1 #4) found elsewhere in this file. `set()`'s own ownership-ledger
# splicing is a DIFFERENT mechanism from concat's slot-reassignment guard
# (docs/status.md's "Array.concat footgun" fix explicitly left this path
# untouched/unaudited) — it already has its own refcount-based
# sibling-alias handling (`leo_array_own`'s doc comment describes exactly
# `items.set(i, items.get(j))`), but the SAME-index self-set case
# (`arr.set(i, arr.get(i))`) was never exercised end to end. Traced
# through by hand: disown(old) drops the ledger refcount to 0, removes
# the entry, and defers it to the current frame; own(val) — the identical
# pointer — then re-takes it from that very frame via
# `leo_frame_take_deep` and re-inserts it into the ledger. No intervening
# scheduler yield inside a single `set()` call, so this round-trip is
# safe by construction — but it was never actually run before. This file
# is the empirical confirmation (run under the ASan-rebuilt runtime, not
# just reasoned about), locking the behavior in as a regression test.

module tests.sdk_array_set_aliasing_test

import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── same-index self-set, owned scalar kind (String) ───────────────────
    Array(String): a = ["x", "y", "z"]
    a.set(1, a.get(1))
    t.assert_eq_int("self-set: length unchanged", a.len(), 3)
    t.assert_eq_string("self-set: value unchanged", a.get(1), "y")
    t.assert_eq_string("self-set: siblings unchanged (0)", a.get(0), "x")
    t.assert_eq_string("self-set: siblings unchanged (2)", a.get(2), "z")

    # Repeat several times on the same slot — if the ledger round-trip
    # ever lost track of the entry (leak) or freed it early (use-after-
    # free), this would corrupt or crash under ASan well before 10 passes.
    Int: i = 0
    loop
        match i >= 10
            true => break
            false =>
                a.set(1, a.get(1))
                i = i + 1
    t.assert_eq_string("self-set: value still correct after 10 repeats", a.get(1), "y")

    # ── same-index self-set, owned nested kind (Array(Int)) ───────────────
    Array(Array(Int)): nested = [[1, 2], [3, 4], [5, 6]]
    nested.set(0, nested.get(0))
    t.assert_eq_int("nested self-set: outer length unchanged", nested.len(), 3)
    t.assert_eq_int("nested self-set: inner length unchanged", nested.get(0).len(), 2)
    t.assert_eq_int("nested self-set: inner value unchanged", nested.get(0).get(1), 2)

    # ── genuine sibling-slot alias: items.set(i, items.get(j)), i != j —
    # the case leo_array_own's own doc comment names as the motivating
    # scenario for its refcount-bump path. Confirms it still round-trips
    # correctly when BOTH the source and destination slots are read/set
    # more than once (real swap-adjacent idiom, not swap itself). ────────
    Array(String): b = ["p", "q", "r"]
    b.set(0, b.get(2))
    t.assert_eq_string("sibling alias: dest now matches source", b.get(0), "r")
    t.assert_eq_string("sibling alias: source untouched", b.get(2), "r")
    t.assert_eq_string("sibling alias: unrelated slot untouched", b.get(1), "q")
    # Now self-set the NEWLY-aliased slot (refcount was bumped to 2 by the
    # sibling-alias set above) — exercises disown's "still referenced by a
    # sibling slot" early-return branch, not the "remove from ledger" one.
    b.set(0, b.get(0))
    t.assert_eq_string("sibling alias + self-set: still correct", b.get(0), "r")
    t.assert_eq_string("sibling alias + self-set: source still correct", b.get(2), "r")

    t.print_summary("Array(T).set() self-aliasing double-release audit (Tier 2 #7)")
    return t.failed
