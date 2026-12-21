# sdk_param_reassign_test.leo — Tier 2 catalog item #2: reassigning a
# function PARAMETER (not a plain local variable) inside one arm of a
# `match`, then returning it unconditionally afterward, used to emit
# wrong/invalid LLVM IR — the merge block unconditionally referenced
# whichever branch's value codegen happened to generate last, dominating
# nothing on the path that didn't take that branch (docs/status.md,
# "LLVM verifier crash on param reassign inside a match arm"). Fixed by
# giving any reassigned parameter the same alloca-backed slot treatment
# `setup_locals` already gives an ordinary local variable — see
# `compiler/src/codegen.rs`'s `reassigned_param_decls`.
#
# The bug's root cause (`self.vars` tracking a parameter as a raw SSA
# register) is shared by every function-generating codegen path that
# registers parameters that way — this file exercises each one: a plain
# top-level `fn`, a `sync fn`, an interface method, a generic
# (monomorphized) interface method, a variadic `fn`, and a lambda literal
# with a block body.

module tests.sdk_param_reassign_test

import core.testing

fn plain_reset_or_keep(x: Array(Int), replace: Bool) -> Array(Int)
    match replace
        true =>
            x = [99, 98]
        false => ()
    return x

sync fn sync_reset_or_keep(x: Array(Int), replace: Bool) -> Array(Int)
    match replace
        true =>
            x = [77]
        false => ()
    return x

sync fn variadic_reset_or_keep(x: Array(Int), replace: Bool, ...) -> Array(Int)
    match replace
        true =>
            x = [55, 56, 57]
        false => ()
    return x

interface Box
    Int: n

    fn reset_or_keep(x: Array(Int), replace: Bool) -> Array(Int)
        match replace
            true =>
                x = [33, 34]
            false => ()
        return x

interface Wrap(T)
    Int: n

    fn reset_or_keep(x: Array(T), replace: Bool) -> Array(T)
        match replace
            true =>
                x = []
            false => ()
        return x

fn make_lambda() -> fn(Int, Bool) -> Int
    return fn(x: Int, replace: Bool) ->
        match replace
            true =>
                x = 999
            false => ()
        return x

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── plain top-level fn ────────────────────────────────────────────────
    Array(Int): a = [1, 2, 3]
    Array(Int): p1 = plain_reset_or_keep(a, true)
    Array(Int): p2 = plain_reset_or_keep(a, false)
    t.assert_eq_int("plain fn: replaced length", p1.len(), 2)
    t.assert_eq_int("plain fn: replaced value", p1.get(0), 99)
    t.assert_eq_int("plain fn: kept length", p2.len(), 3)
    t.assert_eq_int("plain fn: original untouched", a.len(), 3)

    # ── sync fn ──────────────────────────────────────────────────────────
    Array(Int): s1 = sync_reset_or_keep(a, true)
    Array(Int): s2 = sync_reset_or_keep(a, false)
    t.assert_eq_int("sync fn: replaced length", s1.len(), 1)
    t.assert_eq_int("sync fn: replaced value", s1.get(0), 77)
    t.assert_eq_int("sync fn: kept length", s2.len(), 3)

    # ── variadic fn ──────────────────────────────────────────────────────
    Array(Int): v1 = variadic_reset_or_keep(a, true)
    Array(Int): v2 = variadic_reset_or_keep(a, false)
    t.assert_eq_int("variadic fn: replaced length", v1.len(), 3)
    t.assert_eq_int("variadic fn: replaced value", v1.get(0), 55)
    t.assert_eq_int("variadic fn: kept length", v2.len(), 3)
    t.assert_eq_int("variadic fn: kept value", v2.get(0), 1)

    # ── interface method ─────────────────────────────────────────────────
    Box: box = Box(0)
    Array(Int): i1 = box.reset_or_keep(a, true)
    Array(Int): i2 = box.reset_or_keep(a, false)
    t.assert_eq_int("interface method: replaced length", i1.len(), 2)
    t.assert_eq_int("interface method: replaced value", i1.get(0), 33)
    t.assert_eq_int("interface method: kept length", i2.len(), 3)

    # ── generic (monomorphized) interface method ────────────────────────
    Wrap(Int): w = Wrap(0)
    Array(Int): g1 = w.reset_or_keep(a, true)
    Array(Int): g2 = w.reset_or_keep(a, false)
    t.assert_eq_int("generic method: replaced length", g1.len(), 0)
    t.assert_eq_int("generic method: kept length", g2.len(), 3)

    # ── lambda literal (block body) ─────────────────────────────────────
    fn(Int, Bool) -> Int: lam = make_lambda()
    Int: l1 = lam(1, true)
    Int: l2 = lam(1, false)
    t.assert_eq_int("lambda: replaced value", l1, 999)
    t.assert_eq_int("lambda: kept value", l2, 1)

    t.print_summary("Parameter reassignment inside a match arm (Tier 2 #2)")
    return t.failed
