# core.datatype.Set(T) — hash set, written in Leonardo.
#
# Same dense-array + sparse open-addressing index layout as
# core.datatype.HashMap, minus the values array, plus tombstone-based
# removal (HashMap itself still defers removal — see its own header).
# `index` slots: -1 = empty, -2 = tombstone (removed, still blocks the
# probe chain — must NOT stop a lookup early), >= 0 = position in `items`.
# `live` is a parallel Array(Bool) over `items` — a removed entry's slot
# is tombstoned in `index` but its `items`/`live` position isn't reclaimed
# until the next grow(), which also compacts away every tombstone and
# dead entry in one pass (the same self-healing rehash real hash tables
# use to bound tombstone accumulation, keyed off `used` — live + tombstoned
# slots — rather than `count` — live only).
#
# `hasher` MUST be an inline lambda literal (see HashMap(K, V)'s own
# header for why a bare named-function reference crashes on first use).
#
# Build one via Set(fn(x) => ..., core.datatype.HashMap.empty_index(16),
# [], [], 0, 0, 16) — reusing HashMap's empty_index helper since the
# sentinel-prefill requirement is identical.
module core.datatype.Set

import core.datatype.HashMap

public interface Set(T)
    fn(T) -> Int: hasher
    Array(Int):   index
    Array(T):     items
    Array(Bool):  live
    Int:          count
    Int:          used
    Int:          cap

    public sync fn len() -> Int
        return count

    public sync fn is_empty() -> Bool
        return count == 0

    public sync fn contains(x: T) -> Bool
        return slot_of(x) >= 0

    # Returns true if `x` was newly inserted, false if already present.
    public sync fn add(x: T) -> Bool
        match (used + 1) * 4 >= cap * 3
            true => grow()
            false => ()
        Int: s = slot_of(x)
        match s >= 0
            true => return false
            false => ()
        Int: ins = insert_slot_of(x)
        Int: was = index.get(ins)
        match was == (0 - 1)
            true =>
                used = used + 1
            false => ()
        items.append(x)
        live.append(true)
        index.set(ins, items.len() - 1)
        count = count + 1
        return true

    # Returns true if `x` was present and removed.
    public sync fn remove(x: T) -> Bool
        Int: s = slot_of(x)
        match s < 0
            true => return false
            false => ()
        Int: pos = index.get(s)
        live.set(pos, false)
        index.set(s, 0 - 2)
        count = count - 1
        return true

    # Dense copy of live members only — no particular order guaranteed.
    public sync fn to_array() -> Array(T)
        Array(T): result = Array.with_capacity(count)
        Int: n = items.len()
        Int: i = 0
        loop
            match i >= n
                true => break
                false =>
                    match live.get(i)
                        true  => result.append(items.get(i))
                        false => ()
                    i = i + 1
        return result

    public sync fn clear() -> ()
        index = core.datatype.HashMap.empty_index(16)
        items = []
        live = []
        count = 0
        used = 0
        cap = 16
        return ()

    # union/intersection/difference return a deduplicated Array(T) rather
    # than a new Set(T): constructing a fresh instance of a generic
    # interface's OWN enclosing type from within one of its own methods
    # (`Set(...)`  inside a method of `interface Set(T)`) triggers a
    # compiler bug in monomorphization, independent of parameter types —
    # confirmed with a minimal repro (a two-line `clone_empty()` method
    # that just does `Set(T): result = Set(items: [])` and returns it,
    # nothing else in the interface, already fails). The first symptom is
    # always "BinOp Eq not supported for type 'T' in codegen" the moment
    # ANY method needing a real `T == T` comparison (slot_of, here) gets
    # codegenned, since a second, wrongly-unsubstituted monomorphization of
    # the enclosing interface gets emitted alongside the correct one.
    # Returning Array(T) sidesteps it entirely; wrap the result back into a
    # Set via the module's normal construction pattern if one is wanted.
    public sync fn union(other: Array(T)) -> Array(T)
        Array(T): result = to_array()
        Int: i = 0
        Int: n = other.len()
        loop
            match i >= n
                true => break
                false =>
                    match array_contains(result, other.get(i))
                        true  => ()
                        false => result.append(other.get(i))
                    i = i + 1
        return result

    public sync fn intersection(other: Array(T)) -> Array(T)
        Array(T): a = to_array()
        Array(T): result = []
        Int: i = 0
        Int: n = a.len()
        loop
            match i >= n
                true => break
                false =>
                    match array_contains(other, a.get(i))
                        true  => result.append(a.get(i))
                        false => ()
                    i = i + 1
        return result

    # Members of `this` not in `other`.
    public sync fn difference(other: Array(T)) -> Array(T)
        Array(T): a = to_array()
        Array(T): result = []
        Int: i = 0
        Int: n = a.len()
        loop
            match i >= n
                true => break
                false =>
                    match array_contains(other, a.get(i))
                        true  => ()
                        false => result.append(a.get(i))
                    i = i + 1
        return result

    # ── internals ────────────────────────────────────────────────────────

    sync fn array_contains(arr: Array(T), x: T) -> Bool
        Int: i = 0
        Int: n = arr.len()
        loop
            match i >= n
                true => return false
                false => ()
            match arr.get(i) == x
                true  => return true
                false =>
                    i = i + 1

    # Slot holding a live entry equal to x, or -1 when absent. Tombstones
    # (-2) are skipped over, not treated as a stop condition.
    sync fn slot_of(x: T) -> Int
        Int: mask = cap - 1
        Int: s = hasher(x) & mask
        loop
            Int: e = index.get(s)
            match e == (0 - 1)
                true => return 0 - 1
                false => ()
            match e >= 0 and items.get(e) == x
                true  => return s
                false =>
                    s = (s + 1) & mask

    # First reusable slot (a tombstone, preferentially) or empty slot along
    # x's probe chain — caller must have already confirmed x is absent.
    sync fn insert_slot_of(x: T) -> Int
        Int: mask = cap - 1
        Int: s = hasher(x) & mask
        Int: first_tomb = 0 - 1
        loop
            Int: e = index.get(s)
            match e == (0 - 1)
                true =>
                    match first_tomb >= 0
                        true  => return first_tomb
                        false => return s
                false =>
                    match e == (0 - 2)
                        true =>
                            match first_tomb < 0
                                true  =>
                                    first_tomb = s
                                false => ()
                            s = (s + 1) & mask
                        false =>
                            s = (s + 1) & mask
        return 0 - 1

    # Doubles the index and rehashes every LIVE entry into fresh, dense
    # items/live arrays — the one place tombstones and dead entries are
    # actually reclaimed.
    sync fn grow() -> ()
        Int: newcap = cap * 2
        Array(T): old_items = items
        Array(Bool): old_live = live
        Int: old_n = old_items.len()
        index = core.datatype.HashMap.empty_index(newcap)
        items = []
        live = []
        cap = newcap
        used = 0
        Int: i = 0
        loop
            match i >= old_n
                true => break
                false =>
                    match old_live.get(i)
                        true =>
                            Int: ins = insert_slot_of(old_items.get(i))
                            index.set(ins, items.len())
                            items.append(old_items.get(i))
                            live.append(true)
                            used = used + 1
                        false => ()
                    i = i + 1
        return ()
