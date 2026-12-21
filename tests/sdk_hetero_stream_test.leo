# sdk_hetero_stream_test.leo — heterogeneous streams (`stream s(...)`, see
# docs/leonardo-spec.md's "Heterogeneous streams"): a stream whose pushed
# element type is VariadicParam, reusing the variadic-call boxing/downcast
# machinery at the push/read boundary instead of a call boundary.
#
# Also exercises the fix behind this feature actually being safe to use:
# leo_stream_push used to memcpy a pushed pointer's raw bytes into the ring
# buffer with no ownership at all, so a pushed String/Array/interface value
# could be freed by the PRODUCER's own frame teardown before any consumer
# read it — confirmed with a minimal push-then-close repro (no loop), fixed
# by having leo_stream_push detach the value (leo_frame_take_deep) and the
# ring buffer track a per-slot destructor (docs/status.md's "stream ring-
# buffer ownership" writeup; runtime/memory_stream_test.c covers the C-level
# mechanism directly under ASan). This file is the end-to-end proof.

module tests.sdk_hetero_stream_test

import core.testing

interface Session
    String: token

    sync fn get_token() -> String
        return token

stream events(...)
    push 42
    push 3.5
    push true
    push 9 as Byte
    push "literal-string"
    push [1 as Byte, 2 as Byte, 3 as Byte]
    push Session(token: "session-token")
    close

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Cursor(VariadicParam): cur = events.subscribe()
    start stream events

    match cur.read()
        Some(v: VariadicParam) => t.assert_eq_int("Int round-trip", v as Int, 42)
        None => t.assert_true("Int present", false)

    match cur.read()
        Some(v: VariadicParam) => t.assert_eq_float("Float round-trip", v as Float, 3.5, 0.0001)
        None => t.assert_true("Float present", false)

    match cur.read()
        Some(v: VariadicParam) => t.assert_true("Bool round-trip", v as Bool)
        None => t.assert_true("Bool present", false)

    match cur.read()
        Some(v: VariadicParam) => t.assert_eq_int("Byte round-trip", (v as Byte) as Int, 9)
        None => t.assert_true("Byte present", false)

    match cur.read()
        Some(v: VariadicParam) => t.assert_eq_string("String round-trip", v as String, "literal-string")
        None => t.assert_true("String present", false)

    match cur.read()
        Some(v: VariadicParam) =>
            Array(Byte): arr = v as Array(Byte)
            t.assert_eq_int("Array(Byte) round-trip len", arr.len(), 3)
            t.assert_eq_int("Array(Byte) round-trip elem", arr.get(1) as Int, 2)
        None => t.assert_true("Array(Byte) present", false)

    match cur.read()
        Some(v: VariadicParam) =>
            Session: s = v as Session
            t.assert_eq_string("interface round-trip", s.get_token(), "session-token")
        None => t.assert_true("interface present", false)

    match cur.read()
        Some(v: VariadicParam) => t.assert_true("stream should be closed by now (unexpectedly Some)", false)
        None => t.assert_true("stream closed after 7 pushes", true)

    # ── wrong-cast on a stream-delivered value raises TypeError, same as
    # a variadic call's params.get(i) as T. ──────────────────────────────
    stream one_int(...)
        push 7
        close

    Cursor(VariadicParam): cur2 = one_int.subscribe()
    one_int.start
    Bool: caught = false
    match cur2.read()
        Some(v: VariadicParam) =>
            try
                Bool: bogus = v as Bool
                t.assert_true("wrong-tag cast should have raised", false)
            catch TypeError(msg: String)
                caught = true
        None => t.assert_true("one_int present", false)
    t.assert_true("wrong-tag downcast on a stream-delivered value raises TypeError", caught)

    # ── named-variable String producer: push must detach/own it without
    # corrupting the CALLER's own variable — same producer taxonomy as
    # variadic call arguments. ────────────────────────────────────────
    stream local_events(...)
        String: named = "named-value"
        push named
        push named.len()
        close

    Cursor(VariadicParam): cur3 = local_events.subscribe()
    local_events.start
    match cur3.read()
        Some(v: VariadicParam) => t.assert_eq_string("named-variable String push round-trip", v as String, "named-value")
        None => t.assert_true("named-variable String present", false)
    match cur3.read()
        Some(v: VariadicParam) => t.assert_eq_int("named.len() pushed after named itself", v as Int, 11)
        None => t.assert_true("named.len() present", false)

    t.print_summary("Heterogeneous streams (stream s(...))")
    return t.failed
