module tests.sdk_stack_deque_test

import core.datatype.Stack
import core.datatype.Deque
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── Stack ────────────────────────────────────────────────────────────────
    Stack(Int): s = Stack(items: [])
    t.assert_true("stack new is empty", s.is_empty())
    match s.pop()
        Some(x: Int) => t.assert_true("empty stack pop should be None", false)
        None => t.assert_true("empty stack pop correctly None", true)
    match s.peek()
        Some(x: Int) => t.assert_true("empty stack peek should be None", false)
        None => t.assert_true("empty stack peek correctly None", true)

    s.push(1)
    s.push(2)
    s.push(3)
    t.assert_eq_int("stack len", s.len(), 3)
    match s.peek()
        Some(x: Int) => t.assert_eq_int("stack peek", x, 3)
        None => t.assert_true("stack peek should be Some", false)
    t.assert_eq_int("stack len unchanged after peek", s.len(), 3)

    match s.pop()
        Some(x: Int) => t.assert_eq_int("stack pop 1 (LIFO)", x, 3)
        None => t.assert_true("stack pop should be Some", false)
    match s.pop()
        Some(x: Int) => t.assert_eq_int("stack pop 2 (LIFO)", x, 2)
        None => t.assert_true("stack pop should be Some", false)
    t.assert_eq_int("stack len after 2 pops", s.len(), 1)

    t.assert_eq_int("stack to_array len", s.to_array().len(), 1)

    s.clear()
    t.assert_true("stack cleared is empty", s.is_empty())

    # push/pop churn — LIFO order preserved across many operations
    Int: i = 0
    loop
        match i >= 50
            true => break
            false => ()
        s.push(i)
        i = i + 1
    Bool: lifo_ok = true
    i = 49
    loop
        match i < 0
            true => break
            false => ()
        match s.pop()
            Some(x: Int) =>
                match x == i
                    true => ()
                    false =>
                        lifo_ok = false
            None =>
                lifo_ok = false
        i = i - 1
    t.assert_true("LIFO order preserved across 50 push/pop", lifo_ok)
    t.assert_true("stack empty after draining", s.is_empty())

    # ── Deque ────────────────────────────────────────────────────────────────
    Deque(Int): d = Deque(items: [])
    t.assert_true("deque new is empty", d.is_empty())
    match d.pop_front()
        Some(x: Int) => t.assert_true("empty deque pop_front should be None", false)
        None => t.assert_true("empty deque pop_front correctly None", true)
    match d.pop_back()
        Some(x: Int) => t.assert_true("empty deque pop_back should be None", false)
        None => t.assert_true("empty deque pop_back correctly None", true)

    d.push_back(2)
    d.push_back(3)
    d.push_front(1)
    t.assert_eq_int("deque len", d.len(), 3)
    match d.peek_front()
        Some(x: Int) => t.assert_eq_int("deque peek_front", x, 1)
        None => t.assert_true("deque peek_front should be Some", false)
    match d.peek_back()
        Some(x: Int) => t.assert_eq_int("deque peek_back", x, 3)
        None => t.assert_true("deque peek_back should be Some", false)

    match d.pop_front()
        Some(x: Int) => t.assert_eq_int("deque pop_front value", x, 1)
        None => t.assert_true("deque pop_front should be Some", false)
    t.assert_eq_int("deque len after pop_front", d.len(), 2)

    match d.pop_back()
        Some(x: Int) => t.assert_eq_int("deque pop_back value", x, 3)
        None => t.assert_true("deque pop_back should be Some", false)
    t.assert_eq_int("deque len after pop_back", d.len(), 1)

    d.clear()
    t.assert_true("deque cleared is empty", d.is_empty())

    # Regression: the exact push_back x3, pop_front, push_back sequence
    # documented in Deque.leo's own header as the repro for the
    # concurrent-array-mutation bug found while building LRUCache (a
    # slice()-assigned-back-into-a-mutated-field ownership leak). Confirms
    # the fix (manual rebuild in pop_front) actually holds.
    #
    # Verified via peek_front/peek_back/len only, deliberately NOT
    # to_array(): to_array() returns a SHARED VIEW (items.slice(0), see
    # the module's own doc comment), and Leonardo's frame-based allocator
    # keeps every temporary alive until the ENCLOSING FRAME tears down
    # (function exit here), not just until the end of its statement — so
    # even an inline, never-named `d.to_array().get(i)` stays a live alias
    # of `d.items` for the rest of this function. Any structural mutation
    # of `d` after that point (push_front/pop_back both reassign `items`)
    # correctly trips the runtime's concurrent-array-mutation guard
    # (LEO_EXC_CONCURRENT_ARRAY_MUTATION, an unhandled trap by design —
    # see leo_array.c) — the guard working as intended, not a bug. So
    # to_array() is used exactly once in this whole test, at the very end,
    # after every mutation of `d` is done.
    d.push_back(10)
    d.push_back(20)
    d.push_back(30)
    match d.pop_front()
        Some(x: Int) => t.assert_eq_int("regression pop_front", x, 10)
        None => t.assert_true("regression pop_front should be Some", false)
    d.push_back(40)
    t.assert_eq_int("regression len after push_back post-pop_front", d.len(), 3)
    match d.peek_front()
        Some(x: Int) => t.assert_eq_int("regression front", x, 20)
        None => t.assert_true("regression peek_front should be Some", false)
    match d.peek_back()
        Some(x: Int) => t.assert_eq_int("regression back", x, 40)
        None => t.assert_true("regression peek_back should be Some", false)

    # Continue mutating after the regression sequence to confirm the
    # container is still healthy, not just that the first post-pop push
    # succeeded.
    d.push_front(5)
    match d.pop_back()
        Some(x: Int) => t.assert_eq_int("post-regression pop_back", x, 40)
        None => t.assert_true("post-regression pop_back should be Some", false)
    t.assert_eq_int("post-regression len", d.len(), 3)

    # Safe to snapshot now: no further mutation of `d` follows for the
    # rest of the function.
    Array(Int): final_snapshot = d.to_array()
    t.assert_eq_int("final snapshot len", final_snapshot.len(), 3)
    t.assert_eq_int("final snapshot[0]", final_snapshot.get(0), 5)
    t.assert_eq_int("final snapshot[1]", final_snapshot.get(1), 20)
    t.assert_eq_int("final snapshot[2]", final_snapshot.get(2), 30)

    t.print_summary("core.datatype.Stack+Deque")
    return t.failed
