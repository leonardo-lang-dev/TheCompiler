# core.datatype.Vector(T) — general-purpose dynamic array.
#
# Array(T) already gives geometric growth, append/get/set/slice/concat/
# fold/map/filter/find. Vector adds the std::vector-style surface Array(T)
# doesn't have: insert/remove at an arbitrary position, pop, first/last,
# contains/index_of, reverse, clear.
#
# insert()/remove_at()/pop()/reverse() rebuild the backing array via a
# manual get()/append() loop rather than items.slice()+.concat() —
# concatenating a view sliced from `items` while `items` itself still holds
# the live reference trips the runtime's shared-buffer mutation guard
# (LEO_EXC_CONCURRENT_ARRAY_MUTATION in leo_array_concat/leo_array_prepend,
# see docs/status.md). The manual rebuild sidesteps it and works for any T.
module core.datatype.Vector

public interface Vector(T)
    Array(T): items

    public sync fn len() -> Int
        return items.len()

    public sync fn is_empty() -> Bool
        return items.len() == 0

    public sync fn get(i: Int) -> T
        return items.get(i)

    public sync fn set(i: Int, v: T) -> ()
        items.set(i, v)
        return ()

    public sync fn first() -> Option(T)
        match items.len() == 0
            true  => return None
            false => return Some(items.get(0))

    public sync fn last() -> Option(T)
        Int: n = items.len()
        match n == 0
            true  => return None
            false => return Some(items.get(n - 1))

    public sync fn push(v: T) -> ()
        items.append(v)
        return ()

    public sync fn pop() -> Option(T)
        Int: n = items.len()
        match n == 0
            true => return None
            false =>
                T: last_val = items.get(n - 1)
                Array(T): result = Array.with_capacity(n - 1)
                Int: i = 0
                loop
                    match i >= n - 1
                        true => break
                        false => ()
                    result.append(items.get(i))
                    i = i + 1
                items = result
                return Some(last_val)

    public sync fn insert(i: Int, v: T) -> ()
        Int: n = items.len()
        Array(T): result = Array.with_capacity(n + 1)
        Int: k = 0
        loop
            match k >= i
                true => break
                false => ()
            result.append(items.get(k))
            k = k + 1
        result.append(v)
        loop
            match k >= n
                true => break
                false => ()
            result.append(items.get(k))
            k = k + 1
        items = result
        return ()

    public sync fn remove_at(i: Int) -> T
        Int: n = items.len()
        T: removed = items.get(i)
        Array(T): result = Array.with_capacity(n - 1)
        Int: k = 0
        loop
            match k >= n
                true => break
                false => ()
            match k == i
                true  => ()
                false => result.append(items.get(k))
            k = k + 1
        items = result
        return removed

    public sync fn contains(v: T) -> Bool
        Int: n = items.len()
        Int: i = 0
        loop
            match i >= n
                true  => return false
                false => ()
            match items.get(i) == v
                true  => return true
                false => ()
            i = i + 1

    public sync fn index_of(v: T) -> Option(Int)
        Int: n = items.len()
        Int: i = 0
        loop
            match i >= n
                true  => return None
                false => ()
            match items.get(i) == v
                true  => return Some(i)
                false => ()
            i = i + 1

    public sync fn reverse() -> ()
        Int: n = items.len()
        Array(T): result = Array.with_capacity(n)
        Int: i = n - 1
        loop
            match i < 0
                true => break
                false => ()
            result.append(items.get(i))
            i = i - 1
        items = result
        return ()

    public sync fn clear() -> ()
        items = []
        return ()

    # Shared read-only view — see the module header for why this is cheap
    # and still safe if the caller structurally mutates the result.
    public sync fn to_array() -> Array(T)
        return items.slice(0)
