module tests.sdk_arraylist_test

import core.datatype.ArrayList
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    ArrayList(Int): al = ArrayList(chunks: [], count: 0)
    t.assert_true("new is empty", al.is_empty())
    t.assert_eq_int("new len", al.len(), 0)

    # append enough to force multiple chunks (chunk_cap == 32)
    Int: i = 0
    loop
        match i >= 70
            true => break
            false => ()
        al.append(i)
        i = i + 1
    t.assert_eq_int("len after 70 appends", al.len(), 70)
    t.assert_false("not empty", al.is_empty())

    # verify every element via get() (walks chunk boundaries)
    Bool: all_ok = true
    i = 0
    loop
        match i >= 70
            true => break
            false => ()
        match al.get(i) == i
            true => ()
            false =>
                all_ok = false
        i = i + 1
    t.assert_true("all 70 elements correct via get", all_ok)

    al.set(35, 9999)
    t.assert_eq_int("get after set mid-chunk", al.get(35), 9999)
    al.set(0, 8888)
    t.assert_eq_int("get after set first", al.get(0), 8888)
    al.set(69, 7777)
    t.assert_eq_int("get after set last", al.get(69), 7777)

    # insert_at forcing a chunk split (inserting into a full chunk)
    al.insert_at(10, 55555)
    t.assert_eq_int("len after insert_at", al.len(), 71)
    t.assert_eq_int("get(10) after insert", al.get(10), 55555)
    t.assert_eq_int("get(11) shifted", al.get(11), 10)
    t.assert_eq_int("get(9) unshifted", al.get(9), 9)

    # insert_at at the very end (== count) delegates to append
    al.insert_at(al.len(), 42424242)
    t.assert_eq_int("get at appended-via-insert_at position", al.get(al.len() - 1), 42424242)

    Int: removed = al.remove_at(10)
    t.assert_eq_int("removed value", removed, 55555)
    t.assert_eq_int("get(10) after remove_at", al.get(10), 10)

    Array(Int): snapshot = al.to_array()
    t.assert_eq_int("to_array len matches", snapshot.len(), al.len())
    t.assert_eq_int("to_array[0]", snapshot.get(0), 8888)

    # out-of-bounds raises IndexOutOfBounds
    try
        al.get(0 - 1)
        t.assert_true("negative get should have raised", false)
    catch core.datatype.ArrayList.IndexOutOfBounds()
        t.assert_true("negative get raised", true)

    try
        al.get(al.len())
        t.assert_true("get at len should have raised", false)
    catch core.datatype.ArrayList.IndexOutOfBounds()
        t.assert_true("get at len raised", true)

    try
        al.remove_at(al.len())
        t.assert_true("remove_at len should have raised", false)
    catch core.datatype.ArrayList.IndexOutOfBounds()
        t.assert_true("remove_at len raised", true)

    try
        al.insert_at(0 - 1, 0)
        t.assert_true("insert_at negative should have raised", false)
    catch core.datatype.ArrayList.IndexOutOfBounds()
        t.assert_true("insert_at negative raised", true)

    al.clear()
    t.assert_true("cleared is empty", al.is_empty())
    t.assert_eq_int("cleared len", al.len(), 0)

    try
        al.get(0)
        t.assert_true("get on empty should have raised", false)
    catch core.datatype.ArrayList.IndexOutOfBounds()
        t.assert_true("get on empty raised", true)

    t.print_summary("core.datatype.ArrayList")
    return t.failed
