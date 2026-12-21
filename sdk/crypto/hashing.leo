# crypto.hashing — hash functions, written in Leonardo.
#
# Two flavors, chosen by the SDK author via the language's own modifiers —
# exactly the distinction the cost model exists to express:
#
#   - digests (default/async fn): real work units over payloads of any
#     size. The scheduler decides placement; on a cluster a large digest
#     is distribution-eligible for free.
#   - key hashes (sync fn): ~ns-scale primitives on datatype hot paths
#     (core.datatype.HashMap's probe loop). sync = same thread, internalized,
#     inlinable — a thunk dispatch would cost ~20x the hash itself.
#
# Only String.byte_at/len are compiler primitives; everything here is
# plain Leonardo arithmetic (i64 mul/xor wrap two's-complement).
module crypto.hashing

# FNV-1a 64-bit constants appear inline below: the offset basis
# -3750763034362895579 (signed form of 14695981039346656037) and the
# prime 1099511628211. Module-level consts require literal initializers
# and a leading minus parses as an expression, so they live in the fns.

# ── Key hashes: hot-path primitives ─────────────────────────────────────

# FNV-1a over the string's bytes. Bit-exact with the reference
# implementation (verified against an independent one in the compiler's
# test suite).
public sync fn hash_str(s: String) -> Int
    Int: h = 0 - 3750763034362895579
    Int: i = 0
    Int: n = s.len()
    loop
        match i >= n
            true => break
            false => ()
        h = (h ^ s.byte_at(i)) * 1099511628211
        i = i + 1
    return h

# splitmix64 finalizer. Leonardo's `>>` is arithmetic (sign-extending),
# so each shift is masked back to the logical-shift value; masks are
# (1 << (64 - k)) - 1 for k = 30, 27, 31.
public sync fn hash_int(x: Int) -> Int
    Int: h = x
    h = (h ^ ((h >> 30) & 17179869183)) * -4658895280553007687
    h = (h ^ ((h >> 27) & 137438953471)) * -7723592293110705685
    h = h ^ ((h >> 31) & 8589934591)
    return h

# ── Digests: schedulable work units ─────────────────────────────────────

# FNV-1a over a whole string — same value as hash_str, but as a default
# (async) fn: for large payloads the scheduler may place it elsewhere.
public fn fnv1a64_str(s: String) -> Int
    return hash_str(s)

# FNV-1a over an Int array, hashing each element's 8 bytes little-endian
# (each of the 8 shifts masked to its logical value).
public fn fnv1a64_ints(data: Array(Int)) -> Int
    Int: seed = 0 - 3750763034362895579
    return data.fold(seed, fn(h, x) => mix_int64(h, x))

# One 64-bit value folded into an FNV-1a state, byte by byte.
sync fn mix_int64(h0: Int, x: Int) -> Int
    Int: h = h0
    Int: b = 0
    Int: i = 0
    loop
        match i >= 8
            true => break
            false => ()
        b = (x >> (i * 8)) & 255
        h = (h ^ b) * 1099511628211
        i = i + 1
    return h

# ── SHA-256 (FIPS 180-4) ─────────────────────────────────────────────────
#
# Every value that represents a 32-bit word is kept as a non-negative Int
# in [0, 2^32) at all times, which is what makes plain `>>` safe to use as
# a logical right shift here without masking first (Leonardo's `>>` is
# arithmetic/sign-extending, but a non-negative value's sign bit — bit 63
# — is never set, so arithmetic and logical shifts coincide). Every `+`
# and `<<` result is masked with `& 4294967295` (0xFFFFFFFF) immediately
# to fold back into 32-bit range (mod 2^32 addition, and `<<` can carry
# bits past 31 that must not survive). There is no bitwise-NOT operator in
# Leonardo; `ch`'s "not e" term is expressed as `e ^ 4294967295` instead —
# XOR against an all-ones 32-bit mask is exactly bitwise complement
# restricted to the low 32 bits, which is all `ch` ever needs.
#
# Digest is schedulable (`sha256`, default fn, arbitrary-size payload,
# same split as `fnv1a64_str` above); the block compression and padding
# are `sync` — CPU-bound arithmetic, no benefit from being a separate
# schedulable unit.

sync fn rotr32(x: Int, n: Int) -> Int
    return ((x >> n) | (x << (32 - n))) & 4294967295

# Appends the mandatory 0x80 byte, zero-pads to 56 mod 64, then appends
# the original bit-length as a 64-bit big-endian integer — the standard
# SHA-256 padding scheme, leaving the result an exact multiple of 64 bytes.
sync fn sha256_pad(data: Array(Byte)) -> Array(Byte)
    return sha256_pad_bits(data, data.len() * 8)

# The same padding for a message whose length is `bit_len` bits although
# `data` holds only its last bytes (the tail an incremental hash keeps back).
sync fn sha256_pad_bits(data: Array(Byte), bit_len: Int) -> Array(Byte)
    Array(Byte): out = []
    out = out.concat(data)
    out.append(128 as Byte)
    loop
        match (out.len() % 64) == 56
            true  => break
            false => out.append(0 as Byte)
    Int: i = 7
    loop
        match i < 0
            true => break
            false =>
                out.append(((bit_len >> (i * 8)) & 255) as Byte)
                i = i - 1
    return out

# Processes one 64-byte block starting at `offset`, returning the updated
# 8-word running hash state.
sync fn sha256_block(h: Array(Int), msg: Array(Byte), offset: Int, k: Array(Int)) -> Array(Int)
    Array(Int): w = []
    Int: t = 0
    loop
        match t >= 16
            true => break
            false =>
                Int: base = offset + t * 4
                Int: word = ((msg.get(base) as Int) << 24) | ((msg.get(base + 1) as Int) << 16) | ((msg.get(base + 2) as Int) << 8) | (msg.get(base + 3) as Int)
                w.append(word)
                t = t + 1
    loop
        match t >= 64
            true => break
            false =>
                Int: s0 = rotr32(w.get(t - 15), 7) ^ rotr32(w.get(t - 15), 18) ^ (w.get(t - 15) >> 3)
                Int: s1 = rotr32(w.get(t - 2), 17) ^ rotr32(w.get(t - 2), 19) ^ (w.get(t - 2) >> 10)
                Int: word = (w.get(t - 16) + s0 + w.get(t - 7) + s1) & 4294967295
                w.append(word)
                t = t + 1
    Int: a = h.get(0)
    Int: b = h.get(1)
    Int: c = h.get(2)
    Int: d = h.get(3)
    Int: e = h.get(4)
    Int: f = h.get(5)
    Int: g = h.get(6)
    Int: hh = h.get(7)
    Int: i = 0
    loop
        match i >= 64
            true => break
            false =>
                Int: bs1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25)
                Int: ch = (e & f) ^ ((e ^ 4294967295) & g)
                Int: temp1 = (hh + bs1 + ch + k.get(i) + w.get(i)) & 4294967295
                Int: bs0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22)
                Int: maj = (a & b) ^ (a & c) ^ (b & c)
                Int: temp2 = (bs0 + maj) & 4294967295
                hh = g
                g = f
                f = e
                e = (d + temp1) & 4294967295
                d = c
                c = b
                b = a
                a = (temp1 + temp2) & 4294967295
                i = i + 1
    Array(Int): out = []
    out.append((h.get(0) + a) & 4294967295)
    out.append((h.get(1) + b) & 4294967295)
    out.append((h.get(2) + c) & 4294967295)
    out.append((h.get(3) + d) & 4294967295)
    out.append((h.get(4) + e) & 4294967295)
    out.append((h.get(5) + f) & 4294967295)
    out.append((h.get(6) + g) & 4294967295)
    out.append((h.get(7) + hh) & 4294967295)
    return out

# The 64 round constants.
sync fn sha256_k() -> Array(Int)
    Array(Int): k = [1116352408, 1899447441, 3049323471, 3921009573, 961987163, 1508970993, 2453635748, 2870763221, 3624381080, 310598401, 607225278, 1426881987, 1925078388, 2162078206, 2614888103, 3248222580, 3835390401, 4022224774, 264347078, 604807628, 770255983, 1249150122, 1555081692, 1996064986, 2554220882, 2821834349, 2952996808, 3210313671, 3336571891, 3584528711, 113926993, 338241895, 666307205, 773529912, 1294757372, 1396182291, 1695183700, 1986661051, 2177026350, 2456956037, 2730485921, 2820302411, 3259730800, 3345764771, 3516065817, 3600352804, 4094571909, 275423344, 430227734, 506948616, 659060556, 883997877, 958139571, 1322822218, 1537002063, 1747873779, 1955562222, 2024104815, 2227730452, 2361852424, 2428436474, 2756734187, 3204031479, 3329325298]
    return k

# The 8-word hash state as its 32 bytes, big-endian.
sync fn sha256_digest(h: Array(Int)) -> Array(Byte)
    Array(Byte): out = []
    Int: j = 0
    loop
        match j >= 8
            true => break
            false =>
                Int: word = h.get(j)
                out.append(((word >> 24) & 255) as Byte)
                out.append(((word >> 16) & 255) as Byte)
                out.append(((word >> 8) & 255) as Byte)
                out.append((word & 255) as Byte)
                j = j + 1
    return out

# The hash state before any input.
sync fn sha256_init() -> Array(Int)
    Array(Int): h = [1779033703, 3144134277, 1013904242, 2773480762, 1359893119, 2600822924, 528734635, 1541459225]
    return h

# 32-byte SHA-256 digest of `data`.
public fn sha256(data: Array(Byte)) -> Array(Byte)
    Array(Int): k = sha256_k()
    Array(Int): h = sha256_init()
    Array(Byte): padded = sha256_pad(data)
    Int: n_blocks = padded.len() / 64
    Int: i = 0
    loop
        match i >= n_blocks
            true => break
            false =>
                h = sha256_block(h, padded, i * 64, k)
                i = i + 1
    return sha256_digest(h)

# ── SHA-256, incremental ────────────────────────────────────────────────
#
# The same compression function over input that arrives in pieces, for
# input too big to hold as one Array(Byte) (a model file of gigabytes):
#
#     Sha256: s = crypto.hashing.sha256_start()
#     s.update(chunk)            # as many times as needed
#     Array(Byte): digest = s.finish()
#
# Any split of the input gives the digest `sha256` gives for the whole.

public interface Sha256
    Array(Int):  state     # the running hash after the last full block
    Array(Byte): pending   # input since that block: fewer than 64 bytes
    Int:         total     # bytes fed so far

    # Feeds more input.
    public sync fn update(data: Array(Byte)) -> ()
        Array(Int): k = sha256_k()
        Array(Byte): msg = pending.concat(data)
        total = total + data.len()
        Int: n_blocks = msg.len() / 64
        Int: i = 0
        loop
            match i >= n_blocks
                true => break
                false =>
                    state = sha256_block(state, msg, i * 64, k)
                    i = i + 1
        Array(Byte): rest = []
        Int: j = n_blocks * 64
        loop
            match j >= msg.len()
                true => break
                false =>
                    rest.append(msg.get(j))
                    j = j + 1
        pending = rest
        return ()

    # The 32-byte digest of everything fed. Leaves the hash as it was, so
    # more input may follow.
    public sync fn finish() -> Array(Byte)
        Array(Int): k = sha256_k()
        Array(Int): h = []
        Int: w = 0
        loop
            match w >= 8
                true => break
                false =>
                    h.append(state.get(w))
                    w = w + 1
        Array(Byte): padded = sha256_pad_bits(pending, total * 8)
        Int: n_blocks = padded.len() / 64
        Int: i = 0
        loop
            match i >= n_blocks
                true => break
                false =>
                    h = sha256_block(h, padded, i * 64, k)
                    i = i + 1
        return sha256_digest(h)

# A hash of the empty input, ready for `update`.
public fn sha256_start() -> Sha256
    Array(Byte): none = []
    return Sha256(sha256_init(), none, 0)

# ── SHA-1 (FIPS 180-1, needed for RFC 6455's WebSocket handshake) ───────
#
# Same 32-bit-word invariants and masking discipline as the SHA-256
# section above (every word kept non-negative in [0, 2^32), every `+`/
# `<<` masked with `& 4294967295` immediately). Reuses sha256_pad
# unmodified — SHA-1 and SHA-256 share byte-for-byte the same
# 0x80-then-zero-pad-to-56-mod-64-then-64-bit-bit-length padding scheme
# (FIPS 180-4 §5.1.1 vs FIPS 180-1 §5.a, identical). Needs a left-rotate
# in addition to rotr32 above — SHA-1's compression function rotates
# left, not right.

sync fn rotl32(x: Int, n: Int) -> Int
    return ((x << n) | (x >> (32 - n))) & 4294967295

# Processes one 64-byte block starting at `offset`, returning the updated
# 5-word running hash state [h0,h1,h2,h3,h4].
sync fn sha1_block(h: Array(Int), msg: Array(Byte), offset: Int) -> Array(Int)
    Array(Int): w = []
    Int: t = 0
    loop
        match t >= 16
            true => break
            false =>
                Int: base = offset + t * 4
                Int: word = ((msg.get(base) as Int) << 24) | ((msg.get(base + 1) as Int) << 16) | ((msg.get(base + 2) as Int) << 8) | (msg.get(base + 3) as Int)
                w.append(word)
                t = t + 1
    loop
        match t >= 80
            true => break
            false =>
                Int: word = rotl32(w.get(t - 3) ^ w.get(t - 8) ^ w.get(t - 14) ^ w.get(t - 16), 1)
                w.append(word)
                t = t + 1
    Int: a = h.get(0)
    Int: b = h.get(1)
    Int: c = h.get(2)
    Int: d = h.get(3)
    Int: e = h.get(4)
    Int: i = 0
    loop
        match i >= 80
            true => break
            false =>
                Int: f = 0
                Int: k = 0
                match i < 20
                    true =>
                        f = (b & c) | ((b ^ 4294967295) & d)
                        k = 1518500249
                    false =>
                        match i < 40
                            true =>
                                f = b ^ c ^ d
                                k = 1859775393
                            false =>
                                match i < 60
                                    true =>
                                        f = (b & c) | (b & d) | (c & d)
                                        k = 2400959708
                                    false =>
                                        f = b ^ c ^ d
                                        k = 3395469782
                Int: temp = (rotl32(a, 5) + f + e + k + w.get(i)) & 4294967295
                e = d
                d = c
                c = rotl32(b, 30)
                b = a
                a = temp
                i = i + 1
    Array(Int): out = []
    out.append((h.get(0) + a) & 4294967295)
    out.append((h.get(1) + b) & 4294967295)
    out.append((h.get(2) + c) & 4294967295)
    out.append((h.get(3) + d) & 4294967295)
    out.append((h.get(4) + e) & 4294967295)
    return out

# 20-byte SHA-1 digest of `data`. Digest is schedulable (default fn,
# same split as sha256 above); sha1_block/rotl32 are sync — CPU-bound
# arithmetic, no benefit from a separate schedulable unit.
public fn sha1(data: Array(Byte)) -> Array(Byte)
    Array(Int): h = [1732584193, 4023233417, 2562383102, 271733878, 3285377520]
    Array(Byte): padded = sha256_pad(data)
    Int: n_blocks = padded.len() / 64
    Int: i = 0
    loop
        match i >= n_blocks
            true => break
            false =>
                h = sha1_block(h, padded, i * 64)
                i = i + 1
    Array(Byte): out = []
    Int: j = 0
    loop
        match j >= 5
            true => break
            false =>
                Int: word = h.get(j)
                out.append(((word >> 24) & 255) as Byte)
                out.append(((word >> 16) & 255) as Byte)
                out.append(((word >> 8) & 255) as Byte)
                out.append((word & 255) as Byte)
                j = j + 1
    return out
