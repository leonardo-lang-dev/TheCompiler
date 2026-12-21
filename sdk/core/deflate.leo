# core.deflate — DEFLATE (RFC 1951), written entirely in pure Leonardo:
# no zlib/miniz FFI anywhere in this file. core.compress already wraps
# zlib for the cluster wire format and net.http's gzip/brotli asset
# encoding (see its own header) — this is a deliberately separate,
# from-scratch implementation, built for core.zip (a ZIP reader/writer
# with no C compression dependency at all) and as a genuine stress test
# of the compiler/runtime: bit-level manipulation, canonical-Huffman
# tree construction (both directions), a hash-chained LZ77 match finder,
# and hot loops that run once per bit/byte of real file data.
#
# Two independent halves:
#   - inflate(): decodes ANY well-formed RFC 1951 stream (stored, fixed-
#     Huffman, and dynamic-Huffman blocks) — including real streams
#     produced by other tools (zlib, Python's zlib module, the system
#     `zip` binary), not just ones this module's own deflate() wrote.
#     The canonical-Huffman table construction and bit-by-bit decode
#     loop are a direct Leonardo port of Mark Adler's `puff.c` (the
#     reference minimal/verified inflate implementation) — same
#     algorithm, same variable roles, just Leonardo's own Array(Int) in
#     place of C arrays/pointers.
#   - deflate(): a real (not maximally-tuned) encoder — a hash-chained
#     LZ77 match finder (32 KiB window, bounded chain depth) feeding a
#     single dynamic-Huffman block that covers the whole input. Huffman
#     code LENGTHS are built via the classic "flat array" construction
#     (each symbol is a leaf; internal nodes are appended past the leaf
#     range; a symbol's code length is its distance to the root via a
#     parent[] walk) rather than an explicit tree/pointer structure —
#     no allocation beyond a few Array(Int)s, and a natural fit for a
#     compiler whose strength is flat-array codegen.
#
# Length-limiting safety net: DEFLATE requires every Huffman code length
# to fit in 15 bits. An UNCONSTRAINED Huffman tree can only exceed that
# if the input's symbol-frequency distribution is skewed enough to need
# the input size to grow like the Fibonacci sequence (the classic
# worst case) — for the ≤286-symbol literal/length alphabet that
# requires a total input size many, many times larger than any real
# file (or any file this runtime could hold in memory at all), so this
# is not a practical risk. `deflate()` still checks for it defensively
# (never assume a codepath is unreachable without checking, this
# project's own root-cause discipline) — if it were ever triggered,
# the block is re-emitted as one or more STORED blocks instead (always
# valid, always representable), rather than producing invalid output.
#
# Both build_lengths() and construct() guarantee at least two codes are
# ever considered "used" per alphabet, sidestepping RFC 1951's
# historical "incomplete code" special case (legal only for a
# single-code distance alphabet, per zlib/puff.c) entirely on the
# ENCODE side; inflate() still recognizes that special case when
# DECODING a third-party stream that uses it (see decode_dynamic()).
module core.deflate

public type DeflateError(message: String)

# ── Small array helpers ──────────────────────────────────────────────

fn filled_array(n: Int, v: Int) -> Array(Int)
    Array(Int): a = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                a.append(v)
                i = i + 1
    return a

fn max_of(a: Array(Int)) -> Int
    Int: n = a.len()
    Int: best = 0
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                match a.get(i) > best
                    true =>
                        best = a.get(i)
                    false => ()
                i = i + 1
    return best

# Highest index whose value is nonzero, or -1 if every entry is zero.
fn last_nonzero_index(a: Array(Int)) -> Int
    Int: i = a.len() - 1
    loop
        match i < 0
            true => break
            false =>
                match a.get(i) != 0
                    true => break
                    false =>
                        i = i - 1
    return i

# ── RFC 1951 §3.2.5 length/distance code tables ──────────────────────

fn length_base_table() -> Array(Int)
    return [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]

fn length_extra_table() -> Array(Int)
    return [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]

fn dist_base_table() -> Array(Int)
    return [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]

fn dist_extra_table() -> Array(Int)
    return [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]

# length (3..258) -> symbol (257..285), the inverse of length_base_table.
fn length_to_symbol(length: Int) -> Int
    return when
        length <= 10 => 257 + (length - 3)
        length <= 12 => 265
        length <= 14 => 266
        length <= 16 => 267
        length <= 18 => 268
        length <= 22 => 269
        length <= 26 => 270
        length <= 30 => 271
        length <= 34 => 272
        length <= 42 => 273
        length <= 50 => 274
        length <= 58 => 275
        length <= 66 => 276
        length <= 82 => 277
        length <= 98 => 278
        length <= 114 => 279
        length <= 130 => 280
        length <= 162 => 281
        length <= 194 => 282
        length <= 226 => 283
        length <= 257 => 284
        _ => 285

# distance (1..32768) -> symbol (0..29), the inverse of dist_base_table.
fn distance_to_symbol(dist: Int) -> Int
    return when
        dist <= 4 => dist - 1
        dist <= 6 => 4
        dist <= 8 => 5
        dist <= 12 => 6
        dist <= 16 => 7
        dist <= 24 => 8
        dist <= 32 => 9
        dist <= 48 => 10
        dist <= 64 => 11
        dist <= 96 => 12
        dist <= 128 => 13
        dist <= 192 => 14
        dist <= 256 => 15
        dist <= 384 => 16
        dist <= 512 => 17
        dist <= 768 => 18
        dist <= 1024 => 19
        dist <= 1536 => 20
        dist <= 2048 => 21
        dist <= 3072 => 22
        dist <= 4096 => 23
        dist <= 6144 => 24
        dist <= 8192 => 25
        dist <= 12288 => 26
        dist <= 16384 => 27
        dist <= 24576 => 28
        _ => 29

# The code-length alphabet's own transmission order (RFC 1951 §3.2.7) —
# shared verbatim by both decode_dynamic() and emit_dynamic_block().
fn cl_order_table() -> Array(Int)
    return [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

fn cl_extra_bits(sym: Int) -> Int
    return when
        sym == 16 => 2
        sym == 17 => 3
        sym == 18 => 7
        _ => 0

# ── Canonical Huffman: decode-table construction + decode ───────────
#
# construct() is puff.c's `construct()`, ported directly: `lengths[i]`
# is symbol i's code length (0 = unused). Returns the (count, symbol)
# decode table plus `left` — 0 means a complete code, negative means
# over-subscribed (invalid), positive means incomplete (legal only for
# a one-code distance alphabet, see decode_dynamic()).

type Huff(count: Array(Int), symbol: Array(Int))
type Constructed(huff: Huff, left: Int)

fn construct(lengths: Array(Int)) -> Constructed
    Int: n = lengths.len()
    Array(Int): count = filled_array(16, 0)
    Int: si = 0
    loop
        match si >= n
            true => break
            false =>
                Int: len = lengths.get(si)
                count.set(len, count.get(len) + 1)
                si = si + 1
    Array(Int): symbol = filled_array(n, 0)
    match count.get(0) == n
        true => return Constructed(Huff(count, symbol), 0)
        false => ()
    Int: left = 1
    Int: len2 = 1
    loop
        match len2 > 15
            true => break
            false =>
                left = left << 1
                left = left - count.get(len2)
                match left < 0
                    true => return Constructed(Huff(count, symbol), left)
                    false => ()
                len2 = len2 + 1
    Array(Int): offs = filled_array(16, 0)
    Int: len3 = 1
    loop
        match len3 >= 15
            true => break
            false =>
                offs.set(len3 + 1, offs.get(len3) + count.get(len3))
                len3 = len3 + 1
    Int: s2 = 0
    loop
        match s2 >= n
            true => break
            false =>
                Int: len4 = lengths.get(s2)
                match len4 != 0
                    true =>
                        Int: idx = offs.get(len4)
                        symbol.set(idx, s2)
                        offs.set(len4, idx + 1)
                    false => ()
                s2 = s2 + 1
    return Constructed(Huff(count, symbol), left)

# ── Fixed (static) Huffman tables, RFC 1951 §3.2.6 ──────────────────

fn fixed_lit_lengths() -> Array(Int)
    Array(Int): lengths = []
    Int: i = 0
    loop
        match i >= 288
            true => break
            false =>
                Int: len = when
                    i < 144 => 8
                    i < 256 => 9
                    i < 280 => 7
                    _ => 8
                lengths.append(len)
                i = i + 1
    return lengths

fn fixed_dist_lengths() -> Array(Int)
    return filled_array(30, 5)

# ── Inflate: input bits + growing output, all as one interface so
# every helper below is a method (implicit-self field/sibling-method
# access) rather than a bare function needing an instance handed to it
# from outside — Leonardo interfaces have no `self` to pass around.
interface Inflater
    Array(Byte): data
    Int: pos
    Int: bitbuf
    Int: bitcnt
    Array(Byte): out

    # puff.c's `bits()`: LSB-first within each byte (RFC 1951 §3.1.1).
    public fn bits(need: Int) -> Int
        Int: val = bitbuf
        Int: cnt = bitcnt
        loop
            match cnt >= need
                true => break
                false =>
                    Int: b = 0
                    match pos < data.len()
                        true =>
                            b = data.get(pos) as Int
                            pos = pos + 1
                        false => ()
                    val = val | (b << cnt)
                    cnt = cnt + 8
        bitbuf = val >> need
        bitcnt = cnt - need
        return val & ((1 << need) - 1)

    public fn align() -> ()
        bitbuf = 0
        bitcnt = 0
        return ()

    public fn read_raw_u16() -> Int
        Int: lo = 0
        match pos < data.len()
            true =>
                lo = data.get(pos) as Int
                pos = pos + 1
            false => ()
        Int: hi = 0
        match pos < data.len()
            true =>
                hi = data.get(pos) as Int
                pos = pos + 1
            false => ()
        return lo | (hi << 8)

    # Canonical-Huffman bit-by-bit decode — puff.c's `decode()`.
    public fn huffman_decode(h: Huff) -> Int
        Int: code = 0
        Int: first = 0
        Int: index = 0
        Int: len = 1
        loop
            match len > 15
                true => return -1
                false => ()
            code = code | bits(1)
            Int: cnt = h.count.get(len)
            match (code - cnt) < first
                true => return h.symbol.get(index + (code - first))
                false => ()
            index = index + cnt
            first = first + cnt
            first = first << 1
            code = code << 1
            len = len + 1
        return -1

    public fn decode_stored() -> Bool
        align()
        Int: len = read_raw_u16()
        Int: nlen = read_raw_u16()
        match (len ^ 65535) != nlen
            true => return false
            false => ()
        Int: k = 0
        loop
            match k >= len
                true => break
                false =>
                    match pos < data.len()
                        true =>
                            out.append(data.get(pos))
                            pos = pos + 1
                        false => return false
                    k = k + 1
        return true

    public fn decode_codes(lit: Huff, dist: Huff) -> Bool
        Array(Int): len_base = length_base_table()
        Array(Int): len_extra = length_extra_table()
        Array(Int): dist_base = dist_base_table()
        Array(Int): dist_extra = dist_extra_table()
        loop
            Int: sym = huffman_decode(lit)
            match sym < 0
                true => return false
                false => ()
            match sym < 256
                true =>
                    out.append(sym as Byte)
                false =>
                    match sym == 256
                        true => return true
                        false =>
                            match sym > 285
                                true => return false
                                false =>
                                    Int: lidx = sym - 257
                                    Int: extra_n = len_extra.get(lidx)
                                    Int: length = len_base.get(lidx)
                                    match extra_n > 0
                                        true =>
                                            length = length + bits(extra_n)
                                        false => ()
                                    Int: dsym = huffman_decode(dist)
                                    match dsym < 0 or dsym > 29
                                        true => return false
                                        false => ()
                                    Int: dextra_n = dist_extra.get(dsym)
                                    Int: distance = dist_base.get(dsym)
                                    match dextra_n > 0
                                        true =>
                                            distance = distance + bits(dextra_n)
                                        false => ()
                                    match distance > out.len() or distance <= 0
                                        true => return false
                                        false => ()
                                    Int: copy_from = out.len() - distance
                                    Int: k = 0
                                    loop
                                        match k >= length
                                            true => break
                                            false =>
                                                out.append(out.get(copy_from + k))
                                                k = k + 1
        return false

    # RFC 1951 §3.2.7: HLIT+HDIST code lengths, RLE-coded via the
    # code-length alphabet (symbols 0-15 literal, 16/17/18 repeat).
    public fn decode_lengths_rle(cl: Huff, total: Int) -> LengthsResult
        Array(Int): lengths = filled_array(total, 0)
        Int: i = 0
        Int: prev = 0
        loop
            match i >= total
                true => break
                false =>
                    Int: sym = huffman_decode(cl)
                    match sym < 0
                        true => return LengthsResult(false, lengths)
                        false => ()
                    match sym <= 15
                        true =>
                            lengths.set(i, sym)
                            prev = sym
                            i = i + 1
                        false =>
                            Int: rep = 0
                            Int: fill = 0
                            match sym == 16
                                true =>
                                    rep = bits(2) + 3
                                    fill = prev
                                false =>
                                    match sym == 17
                                        true =>
                                            rep = bits(3) + 3
                                            fill = 0
                                            prev = 0
                                        false =>
                                            match sym == 18
                                                true =>
                                                    rep = bits(7) + 11
                                                    fill = 0
                                                    prev = 0
                                                false => return LengthsResult(false, lengths)
                            match i + rep > total
                                true => return LengthsResult(false, lengths)
                                false => ()
                            Int: k = 0
                            loop
                                match k >= rep
                                    true => break
                                    false =>
                                        lengths.set(i, fill)
                                        i = i + 1
                                        k = k + 1
        return LengthsResult(true, lengths)

    public fn decode_dynamic() -> Bool
        Int: hlit = bits(5) + 257
        Int: hdist = bits(5) + 1
        Int: hclen = bits(4) + 4
        Array(Int): cl_order = cl_order_table()
        Array(Int): cl_lengths = filled_array(19, 0)
        Int: i = 0
        loop
            match i >= hclen
                true => break
                false =>
                    cl_lengths.set(cl_order.get(i), bits(3))
                    i = i + 1
        Constructed: cc = construct(cl_lengths)
        match cc.left != 0
            true => return false
            false => ()
        LengthsResult: lr = decode_lengths_rle(cc.huff, hlit + hdist)
        match lr.ok
            false => return false
            true => ()
        Array(Int): lit_lengths = filled_array(hlit, 0)
        Int: a = 0
        loop
            match a >= hlit
                true => break
                false =>
                    lit_lengths.set(a, lr.lengths.get(a))
                    a = a + 1
        Array(Int): dist_lengths = filled_array(hdist, 0)
        Int: b = 0
        loop
            match b >= hdist
                true => break
                false =>
                    dist_lengths.set(b, lr.lengths.get(hlit + b))
                    b = b + 1
        Constructed: lit_c = construct(lit_lengths)
        match lit_c.left != 0
            true => return false
            false => ()
        Constructed: dist_c = construct(dist_lengths)
        # An incomplete distance code (left != 0) is legal ONLY for the
        # historical single-distance-code special case (hdist == 1) —
        # puff.c allows exactly this and nothing else.
        match dist_c.left != 0 and not (dist_c.left == 1 and hdist == 1)
            true => return false
            false => ()
        return decode_codes(lit_c.huff, dist_c.huff)

    public fn run() -> Result(Array(Byte))
        loop
            Int: final = bits(1)
            Int: btype = bits(2)
            match btype
                0 =>
                    match decode_stored()
                        true => ()
                        false => return Err(DeflateError("malformed stored block"))
                1 =>
                    Constructed: lit_c = construct(fixed_lit_lengths())
                    Constructed: dist_c = construct(fixed_dist_lengths())
                    match decode_codes(lit_c.huff, dist_c.huff)
                        true => ()
                        false => return Err(DeflateError("malformed fixed-huffman block"))
                2 =>
                    match decode_dynamic()
                        true => ()
                        false => return Err(DeflateError("malformed dynamic-huffman block"))
                _ =>
                    return Err(DeflateError("invalid block type"))
            match final == 1
                true => break
                false => ()
        return Ok(out)

type LengthsResult(ok: Bool, lengths: Array(Int))

# Decodes a raw (headerless) RFC 1951 DEFLATE stream.
public fn inflate(data: Array(Byte)) -> Result(Array(Byte))
    Array(Byte): out = []
    Inflater: inf = Inflater(data, 0, 0, 0, out)
    return inf.run()

# ── Deflate: LZ77 + dynamic Huffman, all as one interface for the same
# implicit-self reason as Inflater above.
interface Deflater
    Array(Byte): data
    Int: bitbuf
    Int: bitcnt
    Array(Byte): out
    Array(Bool): tok_is_match
    Array(Int): tok_val1
    Array(Int): tok_val2
    Array(Int): freq_ll
    Array(Int): freq_d

    public fn put_bits(value: Int, n: Int) -> ()
        bitbuf = bitbuf | (value << bitcnt)
        bitcnt = bitcnt + n
        loop
            match bitcnt >= 8
                true =>
                    out.append((bitbuf & 255) as Byte)
                    bitbuf = bitbuf >> 8
                    bitcnt = bitcnt - 8
                false => break
        return ()

    public fn put_huffman_code(code: Int, len: Int) -> ()
        Int: k = len - 1
        loop
            match k < 0
                true => break
                false =>
                    put_bits((code >> k) & 1, 1)
                    k = k - 1
        return ()

    public fn align_to_byte() -> ()
        match bitcnt > 0
            true =>
                out.append((bitbuf & 255) as Byte)
                bitbuf = 0
                bitcnt = 0
            false => ()
        return ()

    public fn put_raw_u16(v: Int) -> ()
        out.append((v & 255) as Byte)
        out.append(((v >> 8) & 255) as Byte)
        return ()

    fn hash3(i: Int) -> Int
        Int: b0 = data.get(i) as Int
        Int: b1 = data.get(i + 1) as Int
        Int: b2 = data.get(i + 2) as Int
        Int: h = (b0 * 2654435761) ^ (b1 * 40503) ^ b2
        return h & 32767

    fn match_length(i: Int, cand: Int, n: Int, cap: Int) -> Int
        Int: max_len = n - i
        match max_len > cap
            true =>
                max_len = cap
            false => ()
        Int: k = 0
        loop
            match k >= max_len
                true => break
                false =>
                    match data.get(cand + k) == data.get(i + k)
                        true =>
                            k = k + 1
                        false => break
        return k

    public fn lz77() -> ()
        Int: n = data.len()
        Int: i = 0
        Array(Int): head = filled_array(32768, -1)
        Array(Int): chain = filled_array(n, -1)
        Int: max_chain = 32
        loop
            match i >= n
                true => break
                false =>
                    match i + 3 <= n
                        true =>
                            Int: h = hash3(i)
                            Int: cand = head.get(h)
                            Int: best_len = 0
                            Int: best_dist = 0
                            Int: tries = 0
                            loop
                                Int: too_far = 0
                                match cand >= 0 and (i - cand) > 32768
                                    true =>
                                        too_far = 1
                                    false => ()
                                match cand < 0 or tries >= max_chain or too_far == 1
                                    true => break
                                    false =>
                                        Int: mlen = match_length(i, cand, n, 258)
                                        match mlen > best_len
                                            true =>
                                                best_len = mlen
                                                best_dist = i - cand
                                            false => ()
                                        cand = chain.get(cand)
                                        tries = tries + 1
                            chain.set(i, head.get(h))
                            head.set(h, i)
                            match best_len >= 3
                                true =>
                                    tok_is_match.append(true)
                                    tok_val1.append(best_len)
                                    tok_val2.append(best_dist)
                                    Int: lsym = length_to_symbol(best_len)
                                    freq_ll.set(lsym, freq_ll.get(lsym) + 1)
                                    Int: dsym = distance_to_symbol(best_dist)
                                    freq_d.set(dsym, freq_d.get(dsym) + 1)
                                    i = i + best_len
                                false =>
                                    Int: lit = data.get(i) as Int
                                    tok_is_match.append(false)
                                    tok_val1.append(lit)
                                    tok_val2.append(0)
                                    freq_ll.set(lit, freq_ll.get(lit) + 1)
                                    i = i + 1
                        false =>
                            Int: lit2 = data.get(i) as Int
                            tok_is_match.append(false)
                            tok_val1.append(lit2)
                            tok_val2.append(0)
                            freq_ll.set(lit2, freq_ll.get(lit2) + 1)
                            i = i + 1
        freq_ll.set(256, freq_ll.get(256) + 1)
        return ()

    public fn emit_stored_fallback() -> ()
        Int: n = data.len()
        match n == 0
            true =>
                put_bits(1, 1)
                put_bits(0, 2)
                align_to_byte()
                put_raw_u16(0)
                put_raw_u16(65535)
            false =>
                Int: pos = 0
                loop
                    match pos >= n
                        true => break
                        false =>
                            Int: chunk = n - pos
                            match chunk > 65535
                                true =>
                                    chunk = 65535
                                false => ()
                            Int: is_final = 0
                            match pos + chunk >= n
                                true =>
                                    is_final = 1
                                false => ()
                            put_bits(is_final, 1)
                            put_bits(0, 2)
                            align_to_byte()
                            put_raw_u16(chunk)
                            put_raw_u16(65535 - chunk)
                            Int: k = 0
                            loop
                                match k >= chunk
                                    true => break
                                    false =>
                                        out.append(data.get(pos + k))
                                        k = k + 1
                            pos = pos + chunk
        return ()

    public fn emit_dynamic_block() -> Bool
        Array(Int): lit_lengths = build_lengths(freq_ll)
        Array(Int): dist_lengths = build_lengths(freq_d)
        match max_of(lit_lengths) > 15 or max_of(dist_lengths) > 15
            true => return false
            false => ()
        Int: hlit = last_nonzero_index(lit_lengths) + 1
        match hlit < 257
            true =>
                hlit = 257
            false => ()
        Int: hdist = last_nonzero_index(dist_lengths) + 1
        match hdist < 1
            true =>
                hdist = 1
            false => ()
        Array(Int): lit_codes = codes_from_lengths(lit_lengths)
        Array(Int): dist_codes = codes_from_lengths(dist_lengths)
        Array(Int): combined = []
        Int: a = 0
        loop
            match a >= hlit
                true => break
                false =>
                    combined.append(lit_lengths.get(a))
                    a = a + 1
        Int: b = 0
        loop
            match b >= hdist
                true => break
                false =>
                    combined.append(dist_lengths.get(b))
                    b = b + 1
        ClSeq: cl = build_cl_sequence(combined)
        Array(Int): cl_freq = filled_array(19, 0)
        Int: c = 0
        loop
            match c >= cl.symbols.len()
                true => break
                false =>
                    Int: sy = cl.symbols.get(c)
                    cl_freq.set(sy, cl_freq.get(sy) + 1)
                    c = c + 1
        Array(Int): cl_lengths = build_lengths(cl_freq)
        # The code-length alphabet's OWN code lengths are transmitted as
        # 3-bit fields (RFC 1951 §3.2.7) — representable range 0-7, a
        # much tighter limit than the 15-bit one checked above for the
        # main two alphabets. Found via a real-world stress test (zipping
        # this repository's own ~53 MB of tracked sources): with only 19
        # symbols in this alphabet, an unbalanced frequency distribution
        # reaches depth 8 far more easily than the 286-symbol lit/length
        # alphabet ever reaches depth 16 — not the astronomically-remote
        # case the module header's own length-limiting note describes,
        # a real file actually hit it. Same fallback as the check above:
        # bail out to STORED blocks (still nothing has been written yet).
        match max_of(cl_lengths) > 7
            true => return false
            false => ()
        Array(Int): cl_codes = codes_from_lengths(cl_lengths)
        Array(Int): cl_order = cl_order_table()
        Array(Int): permuted = filled_array(19, 0)
        Int: pi = 0
        loop
            match pi >= 19
                true => break
                false =>
                    permuted.set(pi, cl_lengths.get(cl_order.get(pi)))
                    pi = pi + 1
        Int: hclen = last_nonzero_index(permuted) + 1
        match hclen < 4
            true =>
                hclen = 4
            false => ()

        put_bits(1, 1)
        put_bits(2, 2)
        put_bits(hlit - 257, 5)
        put_bits(hdist - 1, 5)
        put_bits(hclen - 4, 4)
        Int: oi = 0
        loop
            match oi >= hclen
                true => break
                false =>
                    put_bits(cl_lengths.get(cl_order.get(oi)), 3)
                    oi = oi + 1
        Int: ci = 0
        loop
            match ci >= cl.symbols.len()
                true => break
                false =>
                    Int: csym = cl.symbols.get(ci)
                    put_huffman_code(cl_codes.get(csym), cl_lengths.get(csym))
                    Int: cextra_n = cl_extra_bits(csym)
                    match cextra_n > 0
                        true => put_bits(cl.extras.get(ci), cextra_n)
                        false => ()
                    ci = ci + 1
        Array(Int): len_base = length_base_table()
        Array(Int): len_extra = length_extra_table()
        Array(Int): dist_base = dist_base_table()
        Array(Int): dist_extra = dist_extra_table()
        Int: ti = 0
        Int: ntok = tok_is_match.len()
        loop
            match ti >= ntok
                true => break
                false =>
                    match tok_is_match.get(ti)
                        true =>
                            Int: length = tok_val1.get(ti)
                            Int: distance = tok_val2.get(ti)
                            Int: lsym = length_to_symbol(length)
                            put_huffman_code(lit_codes.get(lsym), lit_lengths.get(lsym))
                            Int: lidx = lsym - 257
                            Int: lextra_n = len_extra.get(lidx)
                            match lextra_n > 0
                                true => put_bits(length - len_base.get(lidx), lextra_n)
                                false => ()
                            Int: dsym = distance_to_symbol(distance)
                            put_huffman_code(dist_codes.get(dsym), dist_lengths.get(dsym))
                            Int: dextra_n = dist_extra.get(dsym)
                            match dextra_n > 0
                                true => put_bits(distance - dist_base.get(dsym), dextra_n)
                                false => ()
                        false =>
                            Int: litval = tok_val1.get(ti)
                            put_huffman_code(lit_codes.get(litval), lit_lengths.get(litval))
                    ti = ti + 1
        put_huffman_code(lit_codes.get(256), lit_lengths.get(256))
        align_to_byte()
        return true

    public fn run() -> Array(Byte)
        lz77()
        match emit_dynamic_block()
            true => ()
            false => emit_stored_fallback()
        return out

# Encodes `data` as a single, valid RFC 1951 DEFLATE stream (always
# BFINAL=1, one block — see the module header for why a single dynamic
# block is enough and the stored-block fallback that guarantees this
# never produces an invalid stream regardless of input).
public fn deflate(data: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Deflater: d = Deflater(data, 0, 0, out, [], [], [], filled_array(286, 0), filled_array(30, 0))
    return d.run()

# ── Huffman code-LENGTH construction (encode side): a flat-array
# Huffman merge — each of the n symbols is leaf index 0..n-1; each
# merge step appends one new internal node past the leaf range and
# points both chosen children's parent[] at it; a symbol's final code
# length is the number of parent[] hops from its leaf to the root.
# See the module header for the "force >= 2 active symbols" trick that
# keeps every alphabet's code complete (sidesteps RFC 1951's
# incomplete-code special case on the encode side entirely) and the
# length-limiting safety net (`emit_dynamic_block`'s max_of() check)
# for the astronomically-unlikely-but-checked-anyway case.
fn smallest_active(node_freq: Array(Int), parent: Array(Int), exclude: Int) -> Int
    Int: total = node_freq.len()
    Int: best = -1
    Int: best_freq = 0
    Int: i = 0
    loop
        match i >= total
            true => break
            false =>
                match i == exclude
                    true => ()
                    false =>
                        match node_freq.get(i) >= 0 and parent.get(i) == -1
                            true =>
                                match best == -1 or node_freq.get(i) < best_freq
                                    true =>
                                        best = i
                                        best_freq = node_freq.get(i)
                                    false => ()
                            false => ()
                i = i + 1
    return best

fn build_lengths(freq: Array(Int)) -> Array(Int)
    Int: n = freq.len()
    Array(Int): node_freq = filled_array(2 * n, -1)
    Array(Int): parent = filled_array(2 * n, -1)
    Int: i = 0
    Int: active = 0
    loop
        match i >= n
            true => break
            false =>
                match freq.get(i) > 0
                    true =>
                        node_freq.set(i, freq.get(i))
                        active = active + 1
                    false => ()
                i = i + 1
    match active == 0
        true =>
            node_freq.set(0, 1)
            node_freq.set(1, 1)
            active = 2
        false =>
            match active == 1
                true =>
                    Int: j = 0
                    loop
                        match j >= n
                            true => break
                            false =>
                                match node_freq.get(j) > 0
                                    true =>
                                        j = j + 1
                                    false => break
                    node_freq.set(j, 1)
                    active = 2
                false => ()
    Int: next_node = n
    Int: merges = active - 1
    Int: m = 0
    loop
        match m >= merges
            true => break
            false =>
                Int: first = smallest_active(node_freq, parent, -1)
                Int: second = smallest_active(node_freq, parent, first)
                node_freq.set(next_node, node_freq.get(first) + node_freq.get(second))
                parent.set(first, next_node)
                parent.set(second, next_node)
                next_node = next_node + 1
                m = m + 1
    Array(Int): lengths = filled_array(n, 0)
    Int: k = 0
    loop
        match k >= n
            true => break
            false =>
                match node_freq.get(k) >= 0
                    true =>
                        Int: depth = 0
                        Int: cur = k
                        loop
                            match parent.get(cur) == -1
                                true => break
                                false =>
                                    cur = parent.get(cur)
                                    depth = depth + 1
                        lengths.set(k, depth)
                    false => ()
                k = k + 1
    return lengths

# RFC 1951 §3.2.2: canonical code VALUES from code LENGTHS.
fn codes_from_lengths(lengths: Array(Int)) -> Array(Int)
    Int: n = lengths.len()
    Array(Int): bl_count = filled_array(16, 0)
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                Int: len = lengths.get(i)
                match len > 0
                    true => bl_count.set(len, bl_count.get(len) + 1)
                    false => ()
                i = i + 1
    Array(Int): next_code = filled_array(16, 0)
    Int: code = 0
    Int: bits = 1
    loop
        match bits > 15
            true => break
            false =>
                code = (code + bl_count.get(bits - 1)) << 1
                next_code.set(bits, code)
                bits = bits + 1
    Array(Int): codes = filled_array(n, 0)
    Int: s = 0
    loop
        match s >= n
            true => break
            false =>
                Int: len2 = lengths.get(s)
                match len2 != 0
                    true =>
                        codes.set(s, next_code.get(len2))
                        next_code.set(len2, next_code.get(len2) + 1)
                    false => ()
                s = s + 1
    return codes

# RLE-encodes a code-length sequence via the code-length alphabet
# (symbols 0-15 literal, 16 = repeat previous 3-6x, 17 = repeat zero
# 3-10x, 18 = repeat zero 11-138x) — RFC 1951 §3.2.7, encode direction.
type ClSeq(symbols: Array(Int), extras: Array(Int))

fn build_cl_sequence(seq: Array(Int)) -> ClSeq
    Int: n = seq.len()
    Array(Int): symbols = []
    Array(Int): extras = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                Int: value = seq.get(i)
                Int: run = 1
                loop
                    Int: cont = 0
                    match i + run < n and seq.get(i + run) == value
                        true =>
                            cont = 1
                        false => ()
                    match cont == 1
                        true =>
                            run = run + 1
                        false => break
                match value == 0
                    true =>
                        Int: remaining = run
                        loop
                            match remaining >= 11
                                true =>
                                    Int: take = remaining
                                    match take > 138
                                        true =>
                                            take = 138
                                        false => ()
                                    symbols.append(18)
                                    extras.append(take - 11)
                                    remaining = remaining - take
                                false => break
                        loop
                            match remaining >= 3
                                true =>
                                    Int: take2 = remaining
                                    match take2 > 10
                                        true =>
                                            take2 = 10
                                        false => ()
                                    symbols.append(17)
                                    extras.append(take2 - 3)
                                    remaining = remaining - take2
                                false => break
                        loop
                            match remaining <= 0
                                true => break
                                false =>
                                    symbols.append(0)
                                    extras.append(0)
                                    remaining = remaining - 1
                    false =>
                        symbols.append(value)
                        extras.append(0)
                        Int: remaining2 = run - 1
                        loop
                            match remaining2 >= 3
                                true =>
                                    Int: take3 = remaining2
                                    match take3 > 6
                                        true =>
                                            take3 = 6
                                        false => ()
                                    symbols.append(16)
                                    extras.append(take3 - 3)
                                    remaining2 = remaining2 - take3
                                false => break
                        loop
                            match remaining2 <= 0
                                true => break
                                false =>
                                    symbols.append(value)
                                    extras.append(0)
                                    remaining2 = remaining2 - 1
                i = i + run
    return ClSeq(symbols, extras)
