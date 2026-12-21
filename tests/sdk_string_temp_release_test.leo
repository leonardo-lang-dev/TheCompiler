# sdk_string_temp_release_test.leo — compiler-internal String temporaries
# (gen_binop's is_internal_string_temp, codegen.rs) are freed the instant
# the enclosing operation is done consuming them, never left registered in
# the frame box until the function returns.
#
# Found via a real measured O(n²) blowup: `"a" + (i as String) + "b"`
# inside an n-iteration loop left n never-freed intermediate strings
# sitting in the frame (the nested concat's own result, and the numeric
# cast's result — neither ever bound to a name), and every subsequent
# frame-list search (box adopt, reattach, the reassignment guard on the
# stream producer's own `payload` variable) had to scan past all of
# them — confirmed genuinely quadratic (time/n² roughly constant across
# five data points from n=2000 to n=50000), not just a large constant.
#
# This file is the functional-correctness counterpart to codegen.rs's
# internal_string_temp_* unit tests (which assert the IR shape directly,
# fast and deterministic): a real compiled+executed loop, moderately
# sized, proving the fix doesn't corrupt anything — every intermediate
# really is dead the instant it's freed, never read again afterward.

module tests.sdk_string_temp_release_test

import core.testing

sync fn build(prefix: String, i: Int, suffix: String) -> String
    return prefix + (i as String) + suffix

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Basic correctness: a single chained concat computes the right
    # value — proves freeing the inner concat's own result and the cast's
    # result doesn't corrupt the outer concat that already consumed them. ──
    String: single = build("n=", 42, "-done")
    t.assert_eq_string("chained concat computes correctly", single, "n=42-done")

    # ── Repeated in a loop: every iteration's intermediates (the cast
    # result, the inner concat result) are compiler-internal temporaries
    # freed immediately — proves no cross-iteration corruption from
    # reusing freed memory too eagerly. ──────────────────────────────────
    Int: i = 0
    Bool: all_correct = true
    loop
        match i >= 5000
            true => break
            false => ()
        String: got = build("item-", i, "-end")
        String: want = "item-" + (i as String) + "-end"
        match got == want
            false =>
                all_correct = false
            true => ()
        i = i + 1
    t.assert_true("5000 repeated chained concats all compute correctly", all_correct)

    # ── Longer chain (3 internal intermediates: two nested concats plus
    # a cast) — proves the fix cascades correctly through every level of
    # nesting, not just the shallow two-level case above. ────────────────
    Int: n = 7
    String: chained = "a=" + (n as String) + "-b=" + ((n * 2) as String) + "-c"
    t.assert_eq_string("3-level nested chain computes correctly", chained, "a=7-b=14-c")

    # ── Bool -> String must still work (excluded from the internal-temp
    # release set on purpose — leo_bool_to_string returns a static
    # constant, never frame-registered; releasing it would be a safe
    # no-op, but this proves the cast itself still functions correctly). ──
    Bool: flag = true
    String: with_bool = "flag=" + (flag as String)
    t.assert_eq_string("Bool->String cast (excluded from release) still correct", with_bool, "flag=true")

    t.print_summary("Compiler-internal String temporaries freed on use (frame-box exclusion)")
    return t.failed
