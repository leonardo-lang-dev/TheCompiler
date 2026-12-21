# sdk_stream_test.leo — Stream(T) codegen: module-level stream, inline
# stream, push/pause/close, start stream/pause stream, .start/.subscribe()/
# .read(). Actually RUN (leonardo-c run), not just type-checked — unlike
# tests/16_stream_module.leo / tests/17_stream_inline.leo, which reference
# undefined helper functions and stay as check-only syntax fixtures.
#
# `.read()` blocks (via leo_cursor_read's pthread_cond_wait) until either
# new data arrives or the stream closes, so no sleep/poll is needed to
# synchronize the consumer with the producer thread — subscribing before
# `start`/`.start` is enough.

module tests.sdk_stream_test

import core.testing

stream counter(Int)
    push 1
    push 2
    push 3
    close

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Module-level stream: subscribe before start, read all 3 pushes ──────
    Cursor(Int): cur = counter.subscribe()
    start stream counter

    match cur.read()
        Some(v: Int) => t.assert_eq_int("module stream value 1", v, 1)
        None => t.assert_true("module stream value 1 present", false)

    match cur.read()
        Some(v: Int) => t.assert_eq_int("module stream value 2", v, 2)
        None => t.assert_true("module stream value 2 present", false)

    match cur.read()
        Some(v: Int) => t.assert_eq_int("module stream value 3", v, 3)
        None => t.assert_true("module stream value 3 present", false)

    match cur.read()
        Some(v: Int) => t.assert_true("module stream closed after 3 pushes (unexpectedly Some)", false)
        None => t.assert_true("module stream closed after 3 pushes", true)

    # ── Inline stream: declared, subscribed, started via `.start` ──────────
    Int: total = 0
    stream doubler(Int)
        push 10
        push 20
        push 30
        close

    Cursor(Int): cur2 = doubler.subscribe()
    doubler.start

    match cur2.read()
        Some(v: Int) =>
            total = total + v
        None => t.assert_true("inline stream value 1 present", false)

    match cur2.read()
        Some(v: Int) =>
            total = total + v
        None => t.assert_true("inline stream value 2 present", false)

    match cur2.read()
        Some(v: Int) =>
            total = total + v
        None => t.assert_true("inline stream value 3 present", false)

    t.assert_eq_int("inline stream sum(10,20,30)", total, 60)

    match cur2.read()
        Some(v: Int) => t.assert_true("inline stream closed (unexpectedly Some)", false)
        None => t.assert_true("inline stream closed after 3 pushes", true)

    # ── Two independent cursors on the same inline stream instance ─────────
    Int: total2 = 0
    stream tripler(Int)
        push 100
        push 200
        close

    Cursor(Int): a = tripler.subscribe()
    Cursor(Int): b = tripler.subscribe()
    tripler.start

    match a.read()
        Some(v: Int) =>
            total2 = total2 + v
        None => t.assert_true("cursor a value 1 present", false)
    match b.read()
        Some(v: Int) =>
            total2 = total2 + v
        None => t.assert_true("cursor b value 1 present", false)
    match a.read()
        Some(v: Int) =>
            total2 = total2 + v
        None => t.assert_true("cursor a value 2 present", false)
    match b.read()
        Some(v: Int) =>
            total2 = total2 + v
        None => t.assert_true("cursor b value 2 present", false)

    t.assert_eq_int("two independent cursors both see 100+200 each", total2, 600)

    # ── Self-`pause` inside the body: the push right after it must no-op
    # (leo_stream_push only writes while state == RUNNING), and the stream
    # must still respond to a later `close`. ────────────────────────────────
    stream pauser(Int)
        push 111
        pause
        push 222
        close

    Cursor(Int): cur3 = pauser.subscribe()
    pauser.start

    match cur3.read()
        Some(v: Int) => t.assert_eq_int("pauser value before self-pause", v, 111)
        None => t.assert_true("pauser value before self-pause present", false)

    match cur3.read()
        Some(v: Int) => t.assert_true("pauser push-after-self-pause should have no-opped (unexpectedly Some)", false)
        None => t.assert_true("pauser closed correctly (push after self-pause discarded)", true)

    # `pause stream NAME` (caller-side statement form) on the already-closed
    # module-level `counter` stream — must not crash, no thread involved.
    pause stream counter

    # ── Regression: a SECOND inline stream closing over a Cursor(T) local
    # from a FIRST inline stream, in the same function. `cur.read()`/
    # `.subscribe()` parse as a dedicated `Expr::StreamOp` AST node, not
    # `Expr::MethodCall` — `collect_idents_expr` (codegen.rs), the scanner
    # every free-variable capture pass (gen_lambda, gen_stream_inline) uses,
    # had no arm for it and silently fell through to its `_ => {}`
    # catch-all, so `cur` was never captured into the second stream's
    # closure at all. Compiled fine (no typeck/parse error) but failed
    # NATIVE compilation with "use of undefined value '%cur'" — the
    # generated LLVM IR referenced a register that only existed in the
    # OUTER function. Found building a design where one stream polls a
    # source and a second, internal stream subscribes to the first and
    # caches its rendered output (the shape a periodic-metrics-publisher
    # needs). Fixed by adding the missing `Expr::StreamOp` arm to
    # `collect_idents_expr` (mirroring the arm `expr_contains_bail`, a
    # similar traversal, already had for this exact node). ─────────────────
    stream capture_source(Int)
        push 321
        close

    Cursor(Int): cap_cur = capture_source.subscribe()
    capture_source.start

    stream capture_reader(Int)
        match cap_cur.read()
            Some(v: Int) => push v
            None => push (0 - 1)
        close

    Cursor(Int): cap_cur2 = capture_reader.subscribe()
    capture_reader.start

    match cap_cur2.read()
        Some(v: Int) => t.assert_eq_int("second inline stream correctly captures a Cursor(T) local from the first", v, 321)
        None => t.assert_true("second inline stream's Cursor(T) capture produced a value", false)

    t.print_summary("Stream(T) codegen (module-level + inline, push/close, subscribe/read, multi-cursor, self-pause, pause-stream, cross-stream Cursor capture)")
    return t.failed
