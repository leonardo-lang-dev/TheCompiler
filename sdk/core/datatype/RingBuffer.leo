# core.datatype.RingBuffer(T) — bounded circular buffer, written in Leonardo.
#
# Fixed `capacity`. While not yet full, push() just appends (`items`
# grows toward `capacity` and stops there — it never grows past it).
# Once full, push() overwrites the oldest live element in place via
# `.set()` (no reallocation, no shift) and advances `head` — the classic
# ring-buffer trick, O(1) either way. `head` is the index (into the fixed-
# size `items` backing array) of the current oldest element; logical
# index `i` (0 = oldest, count()-1 = newest) maps to physical index
# `(head + i) % capacity`.
#
# Complements the `Stream(T)` language primitive rather than replacing
# it: `Stream(T)` is the language's built-in async data-flow construct
# (`runtime/memory_stream.c`'s own per-stream ring buffer, LIFO when
# full); this is a plain synchronous SDK data structure for the common
# "keep the last N of something" case (rolling metrics windows, recent-
# history logs, a fixed-size lookback buffer) without needing a stream
# at all.
#
# Build one via RingBuffer(items: [], capacity: <n>, head: 0, count: 0).
module core.datatype.RingBuffer

public interface RingBuffer(T)
    Array(T): items
    Int:      capacity
    Int:      head
    Int:      count

    public sync fn len() -> Int
        return count

    public sync fn is_empty() -> Bool
        return count == 0

    public sync fn is_full() -> Bool
        return count == capacity

    # Logical index (0 = oldest, len()-1 = newest).
    public sync fn get(i: Int) -> T
        return items.get((head + i) % capacity)

    public sync fn peek_oldest() -> Option(T)
        match count == 0
            true  => return None
            false => return Some(items.get(head))

    public sync fn peek_newest() -> Option(T)
        match count == 0
            true  => return None
            false => return Some(items.get((head + count - 1) % capacity))

    # Returns the evicted oldest element if the buffer was already full,
    # None if `v` was simply appended into free space.
    public sync fn push(v: T) -> Option(T)
        match count < capacity
            true =>
                items.append(v)
                count = count + 1
                return None
            false =>
                T: evicted = items.get(head)
                items.set(head, v)
                head = (head + 1) % capacity
                return Some(evicted)

    public sync fn clear() -> ()
        items = []
        head = 0
        count = 0
        return ()

    # Oldest-to-newest snapshot.
    public sync fn to_array() -> Array(T)
        Array(T): result = Array.with_capacity(count)
        Int: i = 0
        loop
            match i >= count
                true => break
                false =>
                    result.append(items.get((head + i) % capacity))
                    i = i + 1
        return result
