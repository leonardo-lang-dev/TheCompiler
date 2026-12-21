# core.datatype.PriorityQueue(T) — binary heap, written in Leonardo.
#
# Generic over T via a comparator lambda (same pattern SortedArray(T) and
# HashMap(K, V) use for cmp/hasher) — `cmp(a, b) < 0` means a comes out
# of the queue BEFORE b (a min-heap by convention; pass a comparator that
# flips the sign for a max-heap).
#
# `items` is a 0-indexed binary heap array: children of i live at 2i+1 and
# 2i+2. push()/pop() are O(log n) via sift_up/sift_down, both of which
# mutate `items` in place with .get()/.set() — no rebuild-the-array
# workaround needed here (unlike Vector/SortedArray's insert/remove),
# since a heap never needs an arbitrary-position insert, only append +
# sift. pop()'s one rebuild is the same "no truncate primitive" shrink
# every other container in this SDK does via Array.with_capacity(n - 1).
#
# `cmp` MUST be an inline lambda literal — see SortedArray(T)'s header
# for why a bare named-function reference crashes on first use.
#
# Build one via PriorityQueue(fn(a, b) => a - b, []) and repeated push(),
# or PriorityQueue(cmp, raw_array) followed by one heapify() call to
# establish the heap invariant in O(n) instead of n pushes' O(n log n).
module core.datatype.PriorityQueue

public interface PriorityQueue(T)
    fn(T, T) -> Int: cmp
    Array(T):        items

    public sync fn len() -> Int
        return items.len()

    public sync fn is_empty() -> Bool
        return items.len() == 0

    public sync fn peek() -> Option(T)
        match items.len() == 0
            true  => return None
            false => return Some(items.get(0))

    public sync fn push(v: T) -> ()
        items.append(v)
        sift_up(items.len() - 1)
        return ()

    public sync fn pop() -> Option(T)
        Int: n = items.len()
        match n == 0
            true => return None
            false => ()
        T: top = items.get(0)
        match n == 1
            true =>
                items = []
                return Some(top)
            false => ()
        T: last = items.get(n - 1)
        Array(T): result = Array.with_capacity(n - 1)
        Int: i = 0
        loop
            match i >= n - 1
                true => break
                false =>
                    result.append(items.get(i))
                    i = i + 1
        result.set(0, last)
        items = result
        sift_down(0)
        return Some(top)

    public sync fn clear() -> ()
        items = []
        return ()

    # Raw heap order, not sorted — use repeated pop() for sorted output.
    public sync fn to_array() -> Array(T)
        return items.slice(0)

    # Establishes the heap invariant over `items` in O(n) — call once
    # right after constructing from an unsorted raw array, instead of
    # pushing every element one at a time (O(n log n)).
    public sync fn heapify() -> ()
        Int: i = items.len() / 2 - 1
        loop
            match i < 0
                true => return ()
                false =>
                    sift_down(i)
                    i = i - 1
        return ()

    # ── internals ────────────────────────────────────────────────────────

    sync fn swap(i: Int, j: Int) -> ()
        T: tmp = items.get(i)
        items.set(i, items.get(j))
        items.set(j, tmp)
        return ()

    sync fn sift_up(i0: Int) -> ()
        Int: i = i0
        loop
            match i == 0
                true => return ()
                false => ()
            Int: parent = (i - 1) / 2
            match cmp(items.get(i), items.get(parent)) < 0
                true =>
                    swap(i, parent)
                    i = parent
                false => return ()

    sync fn sift_down(i0: Int) -> ()
        Int: i = i0
        Int: n = items.len()
        loop
            Int: left = 2 * i + 1
            Int: right = 2 * i + 2
            Int: smallest = i
            match left < n and cmp(items.get(left), items.get(smallest)) < 0
                true =>
                    smallest = left
                false => ()
            match right < n and cmp(items.get(right), items.get(smallest)) < 0
                true =>
                    smallest = right
                false => ()
            match smallest == i
                true => return ()
                false =>
                    swap(i, smallest)
                    i = smallest
        return ()
