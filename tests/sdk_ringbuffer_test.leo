module tests.sdk_ringbuffer_test

import core.datatype.RingBuffer
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    RingBuffer(Int): rb = RingBuffer(items: [], capacity: 3, head: 0, count: 0)
    t.assert_true("new is empty", rb.is_empty())
    t.assert_false("new is not full", rb.is_full())
    match rb.peek_oldest()
        Some(x: Int) => t.assert_true("empty peek_oldest should be None", false)
        None => t.assert_true("empty peek_oldest correctly None", true)

    match rb.push(1)
        Some(x: Int) => t.assert_true("push into free space should not evict", false)
        None => t.assert_true("push into free space correctly no eviction", true)
    match rb.push(2)
        Some(x: Int) => t.assert_true("push into free space should not evict", false)
        None => t.assert_true("push into free space correctly no eviction", true)
    t.assert_eq_int("len after 2 pushes", rb.len(), 2)
    t.assert_false("not full at 2/3", rb.is_full())

    match rb.push(3)
        Some(x: Int) => t.assert_true("push filling last slot should not evict", false)
        None => t.assert_true("push filling last slot correctly no eviction", true)
    t.assert_true("full at 3/3", rb.is_full())
    t.assert_eq_int("len at capacity", rb.len(), 3)

    match rb.peek_oldest()
        Some(x: Int) => t.assert_eq_int("peek_oldest", x, 1)
        None => t.assert_true("peek_oldest should be Some", false)
    match rb.peek_newest()
        Some(x: Int) => t.assert_eq_int("peek_newest", x, 3)
        None => t.assert_true("peek_newest should be Some", false)

    # push while full evicts the oldest
    match rb.push(4)
        Some(x: Int) => t.assert_eq_int("evicted value", x, 1)
        None => t.assert_true("push while full should evict", false)
    t.assert_eq_int("len stays at capacity after eviction", rb.len(), 3)
    match rb.peek_oldest()
        Some(x: Int) => t.assert_eq_int("new oldest after eviction", x, 2)
        None => t.assert_true("peek_oldest should be Some", false)
    match rb.peek_newest()
        Some(x: Int) => t.assert_eq_int("new newest after eviction", x, 4)
        None => t.assert_true("peek_newest should be Some", false)

    t.assert_eq_int("logical get(0)", rb.get(0), 2)
    t.assert_eq_int("logical get(1)", rb.get(1), 3)
    t.assert_eq_int("logical get(2)", rb.get(2), 4)

    # wrap around multiple times
    Int: i = 5
    loop
        match i > 20
            true => break
            false => ()
        rb.push(i)
        i = i + 1
    t.assert_eq_int("len still at capacity after many wraps", rb.len(), 3)
    match rb.peek_newest()
        Some(x: Int) => t.assert_eq_int("newest after many wraps", x, 20)
        None => t.assert_true("peek_newest should be Some", false)
    match rb.peek_oldest()
        Some(x: Int) => t.assert_eq_int("oldest after many wraps", x, 18)
        None => t.assert_true("peek_oldest should be Some", false)

    Array(Int): snapshot = rb.to_array()
    t.assert_eq_int("to_array len", snapshot.len(), 3)
    t.assert_eq_int("to_array[0] oldest-first", snapshot.get(0), 18)
    t.assert_eq_int("to_array[2] newest-last", snapshot.get(2), 20)

    rb.clear()
    t.assert_true("cleared is empty", rb.is_empty())
    match rb.push(100)
        Some(x: Int) => t.assert_true("push after clear should not evict", false)
        None => t.assert_true("push after clear correctly no eviction", true)
    t.assert_eq_int("len after clear+push", rb.len(), 1)

    t.print_summary("core.datatype.RingBuffer")
    return t.failed
