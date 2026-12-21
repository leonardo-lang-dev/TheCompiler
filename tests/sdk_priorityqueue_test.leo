module tests.sdk_priorityqueue_test

import core.datatype.PriorityQueue
import core.strings
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    PriorityQueue(Int): pq = PriorityQueue(cmp: fn(a, b) => a - b, items: [])
    t.assert_true("new is empty", pq.is_empty())
    t.assert_eq_int("new len", pq.len(), 0)
    match pq.peek()
        Some(x: Int) => t.assert_true("empty peek should be None", false)
        None => t.assert_true("empty peek correctly None", true)
    match pq.pop()
        Some(x: Int) => t.assert_true("empty pop should be None", false)
        None => t.assert_true("empty pop correctly None", true)

    pq.push(5)
    pq.push(2)
    pq.push(8)
    pq.push(1)
    pq.push(9)
    pq.push(3)
    t.assert_eq_int("len after 6 pushes", pq.len(), 6)
    match pq.peek()
        Some(x: Int) => t.assert_eq_int("peek is min", x, 1)
        None => t.assert_true("peek should be Some", false)

    # popped in ascending order (min-heap)
    Array(Int): popped = []
    loop
        match pq.is_empty()
            true => break
            false => ()
        match pq.pop()
            Some(x: Int) => popped.append(x)
            None => ()
    t.assert_eq_int("popped count", popped.len(), 6)
    t.assert_eq_int("popped[0]", popped.get(0), 1)
    t.assert_eq_int("popped[1]", popped.get(1), 2)
    t.assert_eq_int("popped[2]", popped.get(2), 3)
    t.assert_eq_int("popped[3]", popped.get(3), 5)
    t.assert_eq_int("popped[4]", popped.get(4), 8)
    t.assert_eq_int("popped[5]", popped.get(5), 9)
    t.assert_true("empty after draining", pq.is_empty())

    # max-heap via flipped comparator
    PriorityQueue(Int): maxpq = PriorityQueue(cmp: fn(a, b) => b - a, items: [])
    maxpq.push(5)
    maxpq.push(2)
    maxpq.push(8)
    match maxpq.peek()
        Some(x: Int) => t.assert_eq_int("max-heap peek is max", x, 8)
        None => t.assert_true("max-heap peek should be Some", false)

    # heapify from a raw unsorted array
    PriorityQueue(Int): hp = PriorityQueue(cmp: fn(a, b) => a - b, items: [7, 3, 9, 1, 5, 2])
    hp.heapify()
    t.assert_eq_int("heapify len unchanged", hp.len(), 6)
    match hp.peek()
        Some(x: Int) => t.assert_eq_int("heapify establishes min at top", x, 1)
        None => t.assert_true("heapify peek should be Some", false)
    Array(Int): hpopped = []
    loop
        match hp.is_empty()
            true => break
            false => ()
        match hp.pop()
            Some(x: Int) => hpopped.append(x)
            None => ()
    t.assert_eq_int("heapify-then-drain[0]", hpopped.get(0), 1)
    t.assert_eq_int("heapify-then-drain[5]", hpopped.get(5), 9)

    # force many growth/shrink cycles, string payload (ptr-typed, exercises
    # the same field-alias/borrowed-element paths as Set/LRUCache's grow()
    # and Array.find()'s Some(elem) boxing)
    PriorityQueue(String): spq = PriorityQueue(cmp: fn(a, b) ->
        match a == b
            true => return 0
            false =>
                match a < b
                    true  => return 0 - 1
                    false => return 1
    , items: [])
    Int: i = 0
    loop
        match i >= 500
            true => break
            false => ()
        spq.push(core.strings.pad_left((500 - i) as String, 4, "0"))
        i = i + 1
    t.assert_eq_int("string pq len after 500 pushes", spq.len(), 500)
    match spq.peek()
        Some(x: String) => t.assert_true("string pq min is '0001'", x == "0001")
        None => t.assert_true("string pq peek should be Some", false)

    Array(String): to_arr = spq.to_array()
    t.assert_eq_int("to_array preserves count", to_arr.len(), 500)

    spq.clear()
    t.assert_true("cleared is empty", spq.is_empty())

    t.print_summary("core.datatype.PriorityQueue")
    return t.failed
