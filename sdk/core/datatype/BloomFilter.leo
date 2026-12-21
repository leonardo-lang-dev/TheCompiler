# core.datatype.BloomFilter(T) — probabilistic set membership, written in Leonardo.
#
# A fixed-size bit array (`bits`, size `m`) plus `k` probe positions per
# element, derived from a SINGLE hash call via Kirsch/Mitzenmacher double
# hashing (`pos_i = h1 + i*h2 mod m`) rather than k independent hash
# functions — the standard trick that makes k probes cost one hash call,
# not k. `add()` sets all k bits; `might_contain()` is true only if every
# one of them is already set — false positives are possible (by design),
# false negatives are not.
#
# On-brand for a distributed-by-default language: a `might_contain()`
# check is the classic guard in front of an expensive or remote lookup
# (skip a round-trip to another node/a disk read when the filter says
# "definitely not present"), at the cost of a small, tunable false-
# positive rate and O(1) memory per check regardless of how many items
# were added — a real Set(T)/HashMap(K, V) grows with the data; this
# doesn't.
#
# `hasher` MUST be an inline lambda literal — see HashMap(K, V)'s header
# for why a bare named-function reference crashes on first use.
#
# Build one via BloomFilter(hasher: fn(x) => ..., bits: <m false-filled
# entries>, m: <m>, k: <k>) — recommended_bits()/recommended_hashes()
# below compute good m/k from an expected item count and a target
# false-positive rate.
module core.datatype.BloomFilter

import core.math

public interface BloomFilter(T)
    fn(T) -> Int: hasher
    Array(Bool):  bits
    Int:          m
    Int:          k

    public sync fn add(x: T) -> ()
        Int: h1 = hasher(x)
        Int: h2 = (h1 >> 32) | 1
        Int: i = 0
        loop
            match i >= k
                true => break
                false =>
                    bits.set(pos_mod(h1 + i * h2), true)
                    i = i + 1
        return ()

    # False positives possible; false negatives are not — if this
    # returns false, x was definitely never added.
    public sync fn might_contain(x: T) -> Bool
        Int: h1 = hasher(x)
        Int: h2 = (h1 >> 32) | 1
        Int: i = 0
        loop
            match i >= k
                true => return true
                false =>
                    match bits.get(pos_mod(h1 + i * h2))
                        true  => ()
                        false => return false
                    i = i + 1

    public sync fn clear() -> ()
        bits = fill_false(m)
        return ()

    # Fraction of bits currently set — rises toward 1.0 (and the real
    # false-positive rate along with it) as more items are added than
    # the filter was sized for.
    public sync fn load_factor() -> Float
        Int: count = 0
        Int: i = 0
        loop
            match i >= m
                true => break
                false =>
                    match bits.get(i)
                        true =>
                            count = count + 1
                        false => ()
                    i = i + 1
        return (count as Float) / (m as Float)

    # ── internals ────────────────────────────────────────────────────────

    sync fn pos_mod(x: Int) -> Int
        Int: r = x % m
        match r < 0
            true  => return r + m
            false => return r

    sync fn fill_false(n: Int) -> Array(Bool)
        Array(Bool): result = Array.with_capacity(n)
        Int: i = 0
        loop
            match i >= n
                true => break
                false =>
                    result.append(false)
                    i = i + 1
        return result

# Optimal bit-array size for `expected_items` entries at a target
# `false_positive_rate` (0 < rate < 1): m = ceil(-n*ln(p) / ln(2)^2).
public fn recommended_bits(expected_items: Int, false_positive_rate: Float) -> Int
    Float: n = expected_items as Float
    Float: ln2 = core.math.ln(2.0)
    Float: m = (0.0 - (n * core.math.ln(false_positive_rate))) / (ln2 * ln2)
    return core.math.ceil(m) as Int

# Optimal number of hash probes for a given bits/expected_items ratio:
# k = round((m/n) * ln(2)), floored at 1.
public fn recommended_hashes(expected_items: Int, bits: Int) -> Int
    Float: ratio = (bits as Float) / (expected_items as Float)
    Int: rounded = core.math.round(ratio * core.math.ln(2.0)) as Int
    match rounded < 1
        true  => return 1
        false => return rounded
