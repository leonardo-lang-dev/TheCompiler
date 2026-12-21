# core.datatype.HashMap — HashMap(K, V), written in Leonardo.
#
# Dense entries + sparse index (the layout that makes iteration a flat
# array walk and serialization deterministic):
#
#   index : Array(Int)  open-addressing slots (power-of-two cap);
#                       -1 = empty, otherwise a position into keys/vals
#   keys  : Array(K)    dense, insertion order — iteration order is
#                       insertion order, guaranteed
#   vals  : Array(V)
#
# The key hash comes in as a lambda field (fn(K) -> Int) supplied at
# construction — the K-specific choice (crypto.hashing.hash_str /
# hash_int) is made where the concrete type is known, so this module
# stays fully generic. All methods are sync: same node, same memory,
# structural mutation under the arrays' ownership rules.
#
# v1 surface: set / get / has / len / keys / values. remove() comes with
# entry compaction in a follow-up.
#
# Construction boilerplate: every HashMap(K, V) literal needs `index`
# pre-filled with `cap` sentinel -1 entries before first use (a fixed-size
# open-addressing table, not `[]`) — use empty_index(cap) below instead of
# writing that loop at each call site. `hasher` is the one field that
# genuinely varies with K (crypto.hashing.hash_int / hash_str / a custom
# lambda) and has no default — free functions in Leonardo can't declare
# their own generic type parameters (only interface methods can use the
# enclosing interface's own K/V), so there's no generic `HashMap.empty()`
# factory to infer K/V from; the one-line pattern below is as short as it
# gets without a new construct:
#
#   sync fn new_int_map() -> HashMap(Int, Int)
#       return HashMap(hasher: fn(k) => crypto.hashing.hash_int(k),
#           index: empty_index(16), keys: [], vals: [], count: 0, cap: 16)
module core.datatype.HashMap

# Pre-filled with `cap` sentinel -1 entries — HashMap's `index` is a
# fixed-size open-addressing table, not a growable list, so it can never
# start as `[]`. Shared by every HashMap(K, V) construction site regardless
# of K/V (see the module header above).
public sync fn empty_index(cap: Int) -> Array(Int)
    Array(Int): idx = []
    Int: i = 0
    loop
        match i >= cap
            true => break
            false => ()
        idx.append(0 - 1)
        i = i + 1
    return idx

public interface HashMap(K, V)
    fn(K) -> Int: hasher
    Array(Int):   index
    Array(K):     keys
    Array(V):     vals
    Int:          count
    Int:          cap

    public sync fn len() -> Int
        return count

    public sync fn has(k: K) -> Bool
        return slot_of(k) >= 0

    public sync fn get(k: K) -> Option(V)
        Int: s = slot_of(k)
        match s < 0
            true => return None
            false => ()
        return Some(vals.get(index.get(s)))

    public sync fn set(k: K, v: V) -> ()
        # grow at 3/4 load, BEFORE probing (slots stay findable)
        match (count + 1) * 4 >= cap * 3
            true => grow()
            false => ()
        Int: s = slot_of(k)
        match s >= 0
            true =>
                vals.set(index.get(s), v)
                return ()
            false => ()
        # miss: append the entry, claim the first free slot on k's chain
        Int: free = free_slot_of(k)
        keys.append(k)
        vals.append(v)
        index.set(free, count)
        count = count + 1
        return ()

    # Removes k if present, returning whether it was found.
    #
    # The freed index slot becomes a TOMBSTONE (-2), not empty (-1): an
    # empty slot is the probe-chain terminator slot_of/free_slot_of stop
    # at, so freeing it to -1 would sever the chain for any OTHER entry
    # that originally probed past this slot during insertion (open-
    # addressing's classic deletion hazard). A tombstone is skipped, not
    # stopped at, by slot_of (see that method's own comment), but is
    # still claimable by a future insert — free_slot_of already treats
    # any negative sentinel as free, no change needed there.
    #
    # Removing from the dense keys/vals arrays uses swap-with-last, not a
    # shift (which would need updating every index entry pointing past
    # the removed position, not just one): move the last live entry into
    # the freed slot's old dense position, then re-probe for THAT moved
    # entry's own index slot (must happen before its old dense position
    # is overwritten) and repoint it here. keys.len()/vals.len() are then
    # shrunk back down to the new `count` — set()'s own miss-path always
    # appends at position `count` via .append(), so keys.len() == count
    # must stay an invariant or a later set() would append past the
    # dense region and corrupt indexing into it.
    public sync fn remove(k: K) -> Bool
        Int: s = slot_of(k)
        match s < 0
            true => return false
            false => ()
        Int: e = index.get(s)
        index.set(s, 0 - 2)
        Int: last = count - 1
        match e == last
            true => ()
            false =>
                Int: moved_slot = slot_of(keys.get(last))
                keys.set(e, keys.get(last))
                vals.set(e, vals.get(last))
                match moved_slot >= 0
                    true => index.set(moved_slot, e)
                    false => ()
        count = count - 1
        keys = shrink_keys(count)
        vals = shrink_vals(count)
        return true

    # Independent copies — the internal arrays stay private. Manual
    # get()/append() loop rather than .copy(): K/V are generic, and
    # .copy() has no generic clone for a non-scalar element type
    # (Any, type/interface, Option, Result) — a monomorphization for a
    # struct-typed K or V (e.g. HashMap(Int, SomeRecordType)) would fail
    # codegen here even if the caller never calls key_list()/value_list()
    # themselves, since every method on a used interface instantiation
    # gets monomorphized eagerly. get()/append() has no such limitation
    # for any K/V.
    public sync fn key_list() -> Array(K)
        Array(K): out = Array.with_capacity(count)
        Int: i = 0
        loop
            match i >= count
                true => break
                false => ()
            out.append(keys.get(i))
            i = i + 1
        return out

    public sync fn value_list() -> Array(V)
        Array(V): out = Array.with_capacity(count)
        Int: i = 0
        loop
            match i >= count
                true => break
                false => ()
            out.append(vals.get(i))
            i = i + 1
        return out

    # ── internals ────────────────────────────────────────────────────────

    # remove()'s own compaction helpers — same manual get()/append()
    # rebuild key_list()/value_list() already use and for the identical
    # reason (K/V generic, .copy() has no clone for a non-scalar element
    # type). Reads the CURRENT keys/vals field (already updated by
    # remove()'s swap-with-last, if any, by the time these run) and
    # returns a fresh array holding just the first `keep` entries.
    sync fn shrink_keys(keep: Int) -> Array(K)
        Array(K): out = Array.with_capacity(keep)
        Int: i = 0
        loop
            match i >= keep
                true => break
                false => ()
            out.append(keys.get(i))
            i = i + 1
        return out

    sync fn shrink_vals(keep: Int) -> Array(V)
        Array(V): out = Array.with_capacity(keep)
        Int: i = 0
        loop
            match i >= keep
                true => break
                false => ()
            out.append(vals.get(i))
            i = i + 1
        return out

    # Slot holding k's entry, or -1 when absent. Must distinguish a truly
    # EMPTY slot (-1, the probe-chain terminator) from a TOMBSTONE (-2,
    # left behind by remove() — see that method's own comment): a
    # tombstone means "something used to probe past here", so the chain
    # has to keep going, not stop, or a live entry further down the same
    # chain would become unreachable.
    sync fn slot_of(k: K) -> Int
        Int: mask = cap - 1
        Int: s = hasher(k) & mask
        loop
            Int: e = index.get(s)
            match e == (0 - 1)
                true => return 0 - 1
                false => ()
            match e >= 0 and keys.get(e) == k
                true => return s
                false => ()
            s = (s + 1) & mask

    # First reusable slot on k's probe chain (for a key known to be
    # absent) — "reusable" already means "any negative sentinel", empty
    # (-1) or tombstone (-2) alike, so no change is needed here for
    # remove()'s tombstones to be correctly recycled by a later insert.
    sync fn free_slot_of(k: K) -> Int
        Int: mask = cap - 1
        Int: s = hasher(k) & mask
        loop
            match index.get(s) < 0
                true => return s
                false => ()
            s = (s + 1) & mask

    # Double the index and re-slot every live entry. The index array is
    # grown IN PLACE (append the new half, clear the old) — the same object
    # stays owned by the map, so no ownership hand-off is needed when a
    # method-local array would otherwise be freed with the method's frame.
    sync fn grow()
        Int: newcap = cap * 2
        Int: i = cap
        loop
            match i >= newcap
                true => break
                false => ()
            index.append(0 - 1)
            i = i + 1
        i = 0
        loop
            match i >= cap
                true => break
                false => ()
            index.set(i, 0 - 1)
            i = i + 1
        cap = newcap
        Int: mask = newcap - 1
        Int: e = 0
        loop
            match e >= count
                true => break
                false => ()
            Int: s = hasher(keys.get(e)) & mask
            loop
                match index.get(s) < 0
                    true => break
                    false => ()
                s = (s + 1) & mask
            index.set(s, e)
            e = e + 1
        return ()
