# sdk_fnvalue_test.leo — a bare top-level `fn` name used as a first-class
# value (passed where a `fn(...) -> ...`-typed parameter is expected,
# rather than a lambda literal). Found broken (silent runtime crash) while
# building cluster.rpc (Phase D): `Expr::Ident` for a plain fn used to
# return that function's RAW address, but every CALL of a `fn(...)->...`
# value routes through the closure-calling convention (leo_thunk_exec_sync,
# expecting a real closure struct with a hidden captures-ptr first
# argument) — a raw function pointer doesn't have that shape. Fixed via
# ensure_fn_value_wrapper, which lazily builds a small ABI-matching
# trampoline and wraps it in a genuine zero-capture closure, exactly like
# an actual lambda literal would produce. See docs/status.md.

module tests.sdk_fnvalue_test

import core.testing

fn double(x: Int) -> Int
    return x * 2

fn negate(x: Int) -> Int
    return 0 - x

fn apply(f: fn(Int) -> Int, x: Int) -> Int
    return f(x)

fn apply_twice(f: fn(Int) -> Int, x: Int) -> Int
    return f(f(x))

Int: side_effect_total = 0

fn accumulate(x: Int) -> ()
    side_effect_total = side_effect_total + x
    return ()

fn run_with(f: fn(Int) -> (), x: Int) -> ()
    f(x)
    return ()

fn compare_len(a: Int, b: Int) -> Int
    match a < b
        true =>
            return 0 - 1
        false =>
            match a > b
                true => return 1
                false => return 0

fn pick(f: fn(Int, Int) -> Int, a: Int, b: Int) -> Int
    return f(a, b)

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    t.assert_eq_int("apply(double, 21)", apply(double, 21), 42)
    t.assert_eq_int("apply(negate, 5)", apply(negate, 5), 0 - 5)
    t.assert_eq_int("apply_twice(double, 3)", apply_twice(double, 3), 12)

    # The SAME bare fn value used as an argument more than once — proves
    # ensure_fn_value_wrapper's idempotent generation doesn't emit a
    # duplicate (and therefore invalid) LLVM symbol on the second use.
    t.assert_eq_int("apply(double, 10) again", apply(double, 10), 20)

    # Void-returning fn value, invoked for its side effect only — a
    # separate closure-ABI shape (no return-value load at all) from the
    # Int-returning cases above.
    run_with(accumulate, 5)
    run_with(accumulate, 7)
    t.assert_eq_int("accumulate side effects", side_effect_total, 12)

    # A block-form (multi-statement) lambda LITERAL passed directly as a
    # generic fn(...)->... argument — previously a real compiler bug, not
    # a stub: gen_lambda's return-type inference only registered the
    # lambda's PARAMS before inferring the type of its `return` expression,
    # never its own body-local var decls. `return y` where `y` was declared
    # inside the lambda's body (not a param) fell through infer_ty's Any
    # default, which llvm_ty maps to `ptr` — so the lifted function got
    # declared returning `ptr` while its body actually computed and
    # returned a plain i64, an LLVM verifier failure the moment this path
    # was exercised end to end (`leo_ptr_adopt`/`leo_ptr_escape` called on
    # a scalar). Fixed by pre-registering the body's own var-decl types
    # (collect_var_decls, same as the lifted function's real codegen
    # already does) before running the return-type scan.
    t.assert_eq_int(
        "block-form lambda literal as a generic fn(...)->... argument",
        apply(fn(x) ->
            Int: y = x * 3
            return y
        , 5),
        15
    )

    # Same bug, but the offending `return` lives inside a `match` arm
    # (not a top-level statement) AND references a body-local var, not a
    # param — the two return-type-inference concerns (first_ret's
    # recursion into match arms, and this fix's var-decl registration)
    # composed correctly, not just each working in isolation.
    t.assert_eq_int(
        "block-form lambda with a match-nested return referencing a local",
        apply(fn(x) ->
            Int: doubled = x * 2
            match doubled > 5
                true => return doubled
                false => return 0
        , 4),
        8
    )

    # A NAMED function (not a lambda literal) with the same match-nested-
    # return shape, passed as a two-argument fn-value — the
    # PriorityQueue(T)/SortedArray(T)-style comparator pattern this
    # function's return-type inference was originally hardened for
    # (docs/status.md), confirmed still correct after this fix.
    t.assert_eq_int("pick(compare_len, 3, 7)", pick(compare_len, 3, 7), 0 - 1)
    t.assert_eq_int("pick(compare_len, 7, 3)", pick(compare_len, 7, 3), 1)
    t.assert_eq_int("pick(compare_len, 4, 4)", pick(compare_len, 4, 4), 0)

    t.print_summary("bare fn-as-value")
    return t.failed
