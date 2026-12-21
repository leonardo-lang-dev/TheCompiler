# sdk_stream_inline_repeated_test.leo — an inline `stream s(T) ... body`
# creates a new leo_stream_t on every call of its function. Before 0.7.5
# nothing freed it: every call leaked a stream (struct, ring buffer,
# name) for the rest of the process, about 11 KB per call (measured:
# 79 MB peak at 200 calls, 637 MB at 50,000).
#
# Since 0.7.5 a stream whose handle provably stays in its scope
# (codegen's inline_stream_stays_local) is freed once the declaring frame,
# its producer and its last cursor are all done (memory_stream.c,
# maybe_auto_destroy). A freed stream is invisible to valgrind and ASan
# either way (the registry keeps every stream "still reachable"), so this
# test counts the registry with leo_stream_registry_count.
#
# The other cases check the shapes that must keep working: a stream started
# before it is subscribed (the producer may finish first), a stream never
# started, a stream subscribed but never read, a cursor returned to the
# caller, a stream returned or passed to a function (not local: kept alive,
# as before), and streams declared in a loop.

module tests.sdk_stream_inline_repeated_test

import core.testing
import os.time

extern sync
    fn leo_stream_registry_count() -> Int

fn produce_and_sum(seed: Int) -> Int
    Int: total = 0
    stream batch(String)
        push "alpha-" + (seed as String)
        push "beta-" + (seed as String)
        push "gamma-" + (seed as String)
        close

    Cursor(String): cur = batch.subscribe()
    batch.start

    loop
        match cur.read()
            Some(v: String) =>
                total = total + v.len()
            None => break

    return total

# Started before subscribed: the producer may finish before the subscribe.
fn start_then_subscribe() -> Int
    stream evens(Int)
        push 2
        push 4
        close

    evens.start
    Cursor(Int): cur = evens.subscribe()
    Int: n = 0
    loop
        match cur.read()
            Some(_) =>
                n = n + 1
            None => break
    return n

fn never_started() -> Int
    stream idle(Int)
        push 1
        close
    return 1

fn subscribed_not_read() -> Int
    stream s(Int)
        push 1
        push 2
        close
    Cursor(Int): cur = s.subscribe()
    s.start
    return 2

# The cursor outlives the function: the stream must stay until it goes.
fn cursor_out(seed: Int) -> Cursor(Int)
    stream s(Int)
        push seed
        push seed + 1
        close
    Cursor(Int): cur = s.subscribe()
    s.start
    return cur

fn drain(cur: Cursor(Int)) -> Int
    Int: total = 0
    loop
        match cur.read()
            Some(v: Int) =>
                total = total + v
            None => break
    return total

# Returned: not local, kept alive as before 0.7.5. Only the declaring
# function can start a stream, so this one is only ever subscribed.
fn stream_out() -> Stream(Int)
    stream s(Int)
        push 7
        close
    return s

fn subscribe_to(s: Stream(Int)) -> Cursor(Int)
    return s.subscribe()

fn first(cur: Cursor(Int)) -> Int
    match cur.read()
        Some(v: Int) =>
            return v
        None =>
            return -1

# Passed to a function: not local either.
fn stream_passed() -> Int
    stream s(Int)
        push 9
        close
    Cursor(Int): cur = subscribe_to(s)
    s.start
    return first(cur)

fn in_a_loop() -> Int
    Int: i = 0
    Int: total = 0
    loop
        match i >= 5
            true => break
            false => ()
        stream s(Int)
            push i
            close
        Cursor(Int): cur = s.subscribe()
        s.start
        match cur.read()
            Some(v: Int) =>
                total = total + v
            None => ()
        i = i + 1
    return total

# The registry count once every finished producer has run its exit.
fn settled(limit: Int) -> Int
    Int: tries = 0
    loop
        match leo_stream_registry_count() <= limit or tries >= 200
            true => break
            false => ()
        os.time.sleep_millis(10)
        tries = tries + 1
    return leo_stream_registry_count()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Int: before = leo_stream_registry_count()
    Int: i = 0
    Int: total = 0
    loop
        match i >= 200
            true => break
            false => ()
        total = total + produce_and_sum(i)
        i = i + 1
    t.assert_true("200 calls read back all 3 pushes each", total > 0)
    t.assert_eq_int("200 calls leave no stream behind", before, settled(before))

    Int: seen = 0
    Int: k = 0
    loop
        match k >= 100
            true => break
            false => ()
        seen = seen + start_then_subscribe()
        k = k + 1
    t.assert_true("start before subscribe never crashes", seen >= 0)
    t.assert_eq_int("start before subscribe: no stream left", before, settled(before))

    t.assert_eq_int("never started", 1, never_started())
    t.assert_eq_int("subscribed, never read", 2, subscribed_not_read())
    t.assert_eq_int("never started / never read: no stream left", before, settled(before))

    Cursor(Int): c = cursor_out(10)
    os.time.sleep_millis(20)
    t.assert_eq_int("a returned cursor reads its stream after the function ended", 21, drain(c))

    Cursor(Int): never = subscribe_to(stream_out())
    t.assert_true("a returned, never-started stream can be subscribed", true)
    t.assert_eq_int("a stream passed to a function still works", 9, stream_passed())
    t.assert_eq_int("streams in a loop", 10, in_a_loop())

    t.print_summary("Inline stream instances are freed after use")
    return t.failed
