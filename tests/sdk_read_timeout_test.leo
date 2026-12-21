# sdk_read_timeout_test.leo — end-to-end coverage for Cursor(T).read_timeout(ms)
# (C3 of the stream/epoll network I/O plan): the before-deadline data path,
# the clean-stream-close path (still returns None, never a timeout), and
# the genuine-timeout path (raises catchable TimeoutError). Runtime side:
# leo_cursor_read_timeout (runtime/memory_stream.c), additive next to the
# existing indefinite-block leo_cursor_read — this file never touches
# .read() itself, only the new .read_timeout().
module tests.sdk_read_timeout_test

import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Data arrives well before the deadline ───────────────────────────
    stream nums(Int)
        push 1
        push 2
        close

    # Subscribe BEFORE start: fixes this cursor's read_count at the
    # buffer's current (empty) head, so no push racing the producer
    # thread's start-up can be missed.
    Cursor(Int): cur = nums.subscribe()
    nums.start

    match cur.read_timeout(5000)
        Some(v: Int) => t.assert_eq_int("read_timeout sees first push", v, 1)
        None => t.assert_true("unexpected None on first read_timeout", false)

    match cur.read_timeout(5000)
        Some(v: Int) => t.assert_eq_int("read_timeout sees second push", v, 2)
        None => t.assert_true("unexpected None on second read_timeout", false)

    # ── Clean close: None, never a timeout, even with a short deadline ──
    match cur.read_timeout(200)
        Some(v: Int) => t.assert_true("unreachable: stream already closed", false)
        None => t.assert_true("read_timeout reports None on clean close", true)

    # ── Genuine timeout: stream stays open but nothing is ever pushed ───
    stream idle(Int)
        pause

    Cursor(Int): icur = idle.subscribe()
    idle.start

    Bool: caught = false
    String: caught_msg = ""
    try
        match icur.read_timeout(200)
            Some(v: Int) => t.assert_true("unreachable: idle stream pushed nothing", false)
            None => t.assert_true("unreachable: idle stream never closes", false)
    catch TimeoutError(msg: String)
        caught = true
        caught_msg = msg
    t.assert_true("read_timeout raises TimeoutError when genuinely idle", caught)
    t.assert_true("TimeoutError message is non-empty", caught_msg.len() > 0)

    # Program keeps running normally after the caught exception.
    Int: after = 41 + 1
    t.assert_eq_int("execution continues normally after caught TimeoutError", after, 42)

    t.print_summary("Cursor.read_timeout (data/close/timeout paths)")
    return t.failed
