# core.binary — fixed-width integer packing for binary wire formats.
#
# Network byte order (big-endian), the standard convention for wire
# protocols. Pure Leonardo: Byte<->Int casts are zero-extended/modulo-256
# (docs/cast-table.md), so no sign-extension pitfalls, and the bitwise
# operators (<<, >>, &, |) already exist as real expression operators —
# no FFI needed for this. See docs/distributed-scheduler-architecture.md
# §4.2 for why this was confirmed as a non-gap rather than assumed.
module core.binary

public fn pack_u16(n: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append(((n >> 8) & 255) as Byte)
    out.append((n & 255) as Byte)
    return out

public fn pack_u24(n: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append(((n >> 16) & 255) as Byte)
    out.append(((n >> 8) & 255) as Byte)
    out.append((n & 255) as Byte)
    return out

public fn unpack_u24(b: Array(Byte), offset: Int) -> Int
    Int: b0 = b.get(offset) as Int
    Int: b1 = b.get(offset + 1) as Int
    Int: b2 = b.get(offset + 2) as Int
    return (b0 << 16) | (b1 << 8) | b2

public fn pack_u32(n: Int) -> Array(Byte)
    Array(Byte): out = []
    out.append(((n >> 24) & 255) as Byte)
    out.append(((n >> 16) & 255) as Byte)
    out.append(((n >> 8) & 255) as Byte)
    out.append((n & 255) as Byte)
    return out

public fn unpack_u16(b: Array(Byte), offset: Int) -> Int
    Int: hi = b.get(offset) as Int
    Int: lo = b.get(offset + 1) as Int
    return (hi << 8) | lo

public fn unpack_u32(b: Array(Byte), offset: Int) -> Int
    Int: b0 = b.get(offset) as Int
    Int: b1 = b.get(offset + 1) as Int
    Int: b2 = b.get(offset + 2) as Int
    Int: b3 = b.get(offset + 3) as Int
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3

public fn pack_u64(n: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 7
    loop
        match i < 0
            true => break
            false =>
                out.append(((n >> (i * 8)) & 255) as Byte)
                i = i - 1
    return out

# On input with the top bit set, this decodes to a negative Int
# (two's-complement) rather than wrapping — this is intentional, not a
# bug: RFC 6455 §5.2's 64-bit extended payload length requires the MSB
# to be 0, so callers parsing that field can treat a negative result
# from this function as the correct signal that a peer violated it,
# with no separate range check needed.
public fn unpack_u64(b: Array(Byte), offset: Int) -> Int
    Int: v = 0
    Int: i = 0
    loop
        match i >= 8
            true => break
            false =>
                v = (v << 8) | (b.get(offset + i) as Int)
                i = i + 1
    return v
