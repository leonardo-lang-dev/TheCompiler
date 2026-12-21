module tests.sdk_vector_test

import core.datatype.Vector
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Vector(Int): v = Vector(items: [])
    t.assert_true("new is empty", v.is_empty())
    t.assert_eq_int("new len", v.len(), 0)
    match v.first()
        Some(x: Int) => t.assert_true("empty first should be None", false)
        None => t.assert_true("empty first correctly None", true)
    match v.pop()
        Some(x: Int) => t.assert_true("empty pop should be None", false)
        None => t.assert_true("empty pop correctly None", true)

    v.push(10)
    v.push(20)
    v.push(30)
    t.assert_eq_int("len after 3 pushes", v.len(), 3)
    t.assert_false("not empty after push", v.is_empty())
    t.assert_eq_int("get(0)", v.get(0), 10)
    t.assert_eq_int("get(2)", v.get(2), 30)

    match v.first()
        Some(x: Int) => t.assert_eq_int("first", x, 10)
        None => t.assert_true("first should be Some", false)
    match v.last()
        Some(x: Int) => t.assert_eq_int("last", x, 30)
        None => t.assert_true("last should be Some", false)

    v.set(1, 99)
    t.assert_eq_int("get after set", v.get(1), 99)

    t.assert_true("contains 99", v.contains(99))
    t.assert_false("contains 20 (overwritten)", v.contains(20))
    match v.index_of(30)
        Some(i: Int) => t.assert_eq_int("index_of 30", i, 2)
        None => t.assert_true("index_of 30 should be Some", false)
    match v.index_of(777)
        Some(i: Int) => t.assert_true("index_of 777 should be None", false)
        None => t.assert_true("index_of 777 correctly None", true)

    v.insert(1, 55)
    t.assert_eq_int("len after insert", v.len(), 4)
    t.assert_eq_int("get(1) after insert", v.get(1), 55)
    t.assert_eq_int("get(2) shifted", v.get(2), 99)

    Int: removed = v.remove_at(0)
    t.assert_eq_int("removed value", removed, 10)
    t.assert_eq_int("len after remove_at", v.len(), 3)
    t.assert_eq_int("get(0) after remove_at", v.get(0), 55)

    match v.pop()
        Some(x: Int) => t.assert_eq_int("pop value", x, 30)
        None => t.assert_true("pop should be Some", false)
    t.assert_eq_int("len after pop", v.len(), 2)

    v.reverse()
    t.assert_eq_int("reversed[0]", v.get(0), 99)
    t.assert_eq_int("reversed[1]", v.get(1), 55)

    Array(Int): snapshot = v.to_array()
    t.assert_eq_int("to_array len", snapshot.len(), 2)

    v.clear()
    t.assert_true("cleared is empty", v.is_empty())
    t.assert_eq_int("cleared len", v.len(), 0)

    # single-element edge cases
    Vector(Int): single = Vector(items: [42])
    match single.pop()
        Some(x: Int) => t.assert_eq_int("single pop", x, 42)
        None => t.assert_true("single pop should be Some", false)
    t.assert_true("single empty after pop", single.is_empty())

    t.print_summary("core.datatype.Vector")
    return t.failed
