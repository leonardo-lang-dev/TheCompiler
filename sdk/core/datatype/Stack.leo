# core.datatype.Stack(T) — LIFO wrapper over Array(T).
#
# push()/peek() are O(1). pop() is O(n): there's no "drop last" primitive on
# Array(T) (only .slice(from), which trims from the front), so it rebuilds
# via a manual get()/append() loop rather than a prefix .copy() (which
# would restrict this to scalar T — see core.datatype.Vector's header for
# the same trade-off, spelled out in more detail).
module core.datatype.Stack

public interface Stack(T)
    Array(T): items

    public sync fn len() -> Int
        return items.len()

    public sync fn is_empty() -> Bool
        return items.len() == 0

    public sync fn push(v: T) -> ()
        items.append(v)
        return ()

    public sync fn pop() -> Option(T)
        Int: n = items.len()
        match n == 0
            true => return None
            false =>
                T: top = items.get(n - 1)
                Array(T): result = Array.with_capacity(n - 1)
                Int: i = 0
                loop
                    match i >= n - 1
                        true => break
                        false => ()
                    result.append(items.get(i))
                    i = i + 1
                items = result
                return Some(top)

    public sync fn peek() -> Option(T)
        Int: n = items.len()
        match n == 0
            true  => return None
            false => return Some(items.get(n - 1))

    public sync fn clear() -> ()
        items = []
        return ()

    public sync fn to_array() -> Array(T)
        return items.slice(0)
