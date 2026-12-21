# core.crc32 — CRC-32 (IEEE 802.3 / zip / gzip / png polynomial), written
# in pure Leonardo, for core.zip's per-entry integrity check.
#
# Bit-by-bit (8 shift/xor steps per byte), not the usual 256-entry
# lookup table: a table needs somewhere to live across calls — either
# recomputed every call (256 iterations of setup work before the first
# real byte, wasteful for small entries) or a module-level `static`
# array (works, but drags in memory_global.c's single-thread coordination
# for a value that's pure, read-only, and never needs cross-node
# consistency). The bit loop is 8x more arithmetic per byte than a
# table lookup, but it's `Int` shift/xor/and — the cheapest possible
# operations — and no SDK module has needed CRC-32 on a hot enough path
# yet to justify the table's bookkeeping. Revisit if profiling ever
# shows this module dominating a real workload.
#
# Leonardo's `>>` is arithmetic (sign-extending) — irrelevant here
# because `crc` is always kept within 0..4294967295 (bit 31 is the
# highest bit ever set), so its sign bit (63) is always 0 and arithmetic
# vs logical right-shift agree.
#
# Default (not `sync`) `fn`, matching crypto.hashing's sha256/sha1: a
# real work unit over a payload of any size (a whole zip entry, possibly
# a large file), not a nanosecond-scale hot-path primitive — the
# scheduler should be free to place it, same reasoning that split
# hashing.leo's own hash_str/hash_int (sync, hot HashMap-probe path)
# from sha256/sha1 (default, digest-shaped).
module core.crc32

# 0xEDB88320 — the reversed CRC-32 polynomial.
const Int: POLY = 3988292384

public fn crc32(data: Array(Byte)) -> Int
    Int: crc = 4294967295  # 0xFFFFFFFF — initial value
    Int: n = data.len()
    Int: i = 0
    loop
        match i >= n
            true => break
            false => ()
        crc = crc ^ (data.get(i) as Int)
        Int: bit = 0
        loop
            match bit >= 8
                true => break
                false => ()
            match (crc & 1) == 1
                true =>
                    crc = (crc >> 1) ^ POLY
                false =>
                    crc = crc >> 1
            bit = bit + 1
        i = i + 1
    return crc ^ 4294967295
