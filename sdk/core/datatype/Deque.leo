# core.datatype.Deque(T) — double-ended queue over Array(T).
#
# Both ends are O(1) amortized on the push side: push_back is a plain
# append; push_front uses the `[v] + items` idiom, which the compiler
# lowers to leo_array_prepend — the array ABI keeps slack on BOTH ends
# specifically for this (see leo_array.c's grow-left/grow-right comments),
# so this is not a naive O(n) shift.
#
# pop_front() rebuilds `items` manually (get()/append(), O(n)) rather
# than the cheaper-looking `items = items.slice(1)`: a slice() view
# assigned back into a field the container goes on to mutate again is
# broken — reassignment never frees the OLD field value (see the
# leak-on-field-reassignment note elsewhere in this SDK), so the
# buffer's shared refcount never drops back to 1, and the runtime's
# concurrent-mutation guard then treats `items` as permanently shared:
# the very next push_back()/push_front() raises
# LEO_EXC_CONCURRENT_ARRAY_MUTATION (surfacing as a SIGILL trap).
# Confirmed with a minimal repro — push_back x3, pop_front, push_back —
# while building core.datatype.LRUCache, which hit the identical bug in
# its own recency-order array. pop_back already avoided this (its own
# comment notes slice() only trims from the front, so it was never a
# candidate there) — pop_front was the one place this module still used
# it.
module core.datatype.Deque

public interface Deque(T)
    Array(T): items

    public sync fn len() -> Int
        return items.len()

    public sync fn is_empty() -> Bool
        return items.len() == 0

    public sync fn push_back(v: T) -> ()
        items.append(v)
        return ()

    public sync fn push_front(v: T) -> ()
        items = [v] + items
        return ()

    public sync fn pop_front() -> Option(T)
        Int: n = items.len()
        match n == 0
            true  => return None
            false =>
                T: front = items.get(0)
                Array(T): result = Array.with_capacity(n - 1)
                Int: i = 1
                loop
                    match i >= n
                        true => break
                        false =>
                            result.append(items.get(i))
                            i = i + 1
                items = result
                return Some(front)

    # No "drop last" primitive exists, so this is a manual O(n) rebuild.
    public sync fn pop_back() -> Option(T)
        Int: n = items.len()
        match n == 0
            true => return None
            false =>
                T: back = items.get(n - 1)
                Array(T): result = Array.with_capacity(n - 1)
                Int: i = 0
                loop
                    match i >= n - 1
                        true => break
                        false => ()
                    result.append(items.get(i))
                    i = i + 1
                items = result
                return Some(back)

    public sync fn peek_front() -> Option(T)
        match items.len() == 0
            true  => return None
            false => return Some(items.get(0))

    public sync fn peek_back() -> Option(T)
        Int: n = items.len()
        match n == 0
            true  => return None
            false => return Some(items.get(n - 1))

    public sync fn clear() -> ()
        items = []
        return ()

    public sync fn to_array() -> Array(T)
        return items.slice(0)
