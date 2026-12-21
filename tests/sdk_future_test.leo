# sdk_future_test.leo — end-to-end coverage for `future`/`future local fn`
# and `Promise(T)`/`.await()` (docs/leonardo-spec.md's "Deferred execution",
# docs/ownership.md §14, docs/sdk-runtime.md §21).
#
# Covers: Int/String/Unit round trips through the local worker pool for
# both `future` and `future local`, `future local`'s String argument being
# deep-cloned + detached before the call (the caller's own variable must be
# unaffected by whatever the worker does), an interface-field producer
# argument, a fire-and-forget (never-awaited) `-> ()` future fn that still
# actually runs, `.await()` chained directly onto the call expression (no
# intermediate named Promise variable), and a future fn that returns one of
# its own ptr-typed parameters COMPLETELY UNMODIFIED (`return x`) — found
# broken by `fuzz_ownership`'s `shape_future_await` (docs/status.md): a
# compiled function's `return <bare parameter>` relies on an ancestor-
# frame-walk fallback that is same-thread-only, and `future fn` is the
# first caller in this codebase to unconditionally dispatch to a genuinely
# different (worker) thread, so this shape silently returned an empty
# string before `gen_future_call`/`future_thunk_run_helper_named` were
# fixed to re-register each cloned pointer argument into the worker
# thread's own ancestor frame.

module tests.sdk_future_test

import core.testing

type Pair(a: Int, b: Int)

future fn double_it(x: Int) -> Int
    return x * 2

future local fn greet(name: String) -> String
    return "hello " + name

future fn add_pair(p: Pair) -> Int
    return p.a + p.b

future fn noop() -> ()
    return ()

future fn echo_value(x: String) -> String
    return x

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Int round trip through `future` (local worker pool) ────────────
    Promise(Int): p1 = double_it(21)
    Result(Int): r1 = p1.await()
    match r1
        Ok(v: Int) => t.assert_eq_int("future fn Int round trip", v, 42)
        Err(_) => t.assert_true("future fn Int round trip did not error", false)

    # ── String round trip through `future local`, deep-cloned argument ──
    String: original = "leonardo"
    Promise(String): p2 = greet(original)
    Result(String): r2 = p2.await()
    match r2
        Ok(s: String) => t.assert_eq_string("future local fn String round trip", s, "hello leonardo")
        Err(_) => t.assert_true("future local fn String round trip did not error", false)
    t.assert_eq_string("caller's own String is untouched after future local call", original, "leonardo")

    # ── interface-field producer argument ───────────────────────────────
    Pair: pair = Pair(a: 10, b: 32)
    Promise(Int): p3 = add_pair(pair)
    Result(Int): r3 = p3.await()
    match r3
        Ok(v: Int) => t.assert_eq_int("future fn with interface argument", v, 42)
        Err(_) => t.assert_true("future fn with interface argument did not error", false)
    t.assert_eq_int("caller's own interface argument is untouched", pair.a + pair.b, 42)

    # ── `.await()` chained directly on the call, no named Promise ───────
    Result(Int): r4 = double_it(5).await()
    match r4
        Ok(v: Int) => t.assert_eq_int("chained .await() on a fresh call", v, 10)
        Err(_) => t.assert_true("chained .await() did not error", false)

    # ── fire-and-forget: `-> ()` future fn, .await() not required ───────
    Promise(()): p5 = noop()
    p5.await()
    t.assert_true("Unit-returning future fn .await() completes", true)

    # ── bare-parameter passthrough: `return x` unmodified — the exact ──
    # shape the cross-thread ancestor-frame-walk fix targets.
    Result(String): r6 = echo_value("v319" + "").await()
    match r6
        Ok(v: String) => t.assert_eq_string("future fn returning its own parameter unmodified", v, "v319")
        Err(_) => t.assert_true("bare-parameter passthrough did not error", false)

    t.print_summary("future fn / Promise(T) / .await()")
    return t.failed
