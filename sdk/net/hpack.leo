# net.hpack — HPACK header compression (RFC 7541), the field-set
# compression scheme HTTP/2 (RFC 9113 §4.3) requires for every HEADERS
# frame. Server-side scope for this SDK (see net.http2, built on top of
# this module): full decode support (every representation type a real
# client can send) plus a deliberately simple, always-correct encoder
# (see encode_one_header's own comment for why it never uses incremental
# indexing).
#
# The static table (Appendix A, 61 entries) and the canonical Huffman
# code table (Appendix B, 256 symbols + EOS) are exact, byte-for-byte
# transcriptions of golang.org/x/net/http2/hpack's own tables (BSD
# licensed, vendored into Go's standard toolchain at
# /usr/local/go*/src/vendor/golang.org/x/net/http2/hpack/{tables,static_table}.go
# on this machine) — generated mechanically from that source rather than
# hand-transcribed from the RFC text, specifically to avoid a
# transcription error in dense binary constant data that would silently
# corrupt interop with every real HTTP/2 client (the network policy on
# this session blocks fetching rfc-editor.org directly, so this was the
# available authoritative source).
#
# Huffman decode uses a HashMap(Int, Int) keyed by (length << 30 | code)
# instead of a brute-force per-bit scan over all 257 symbols — built
# once per decode_huffman() call, then O(1) average per bit consumed,
# rather than O(257) per bit.
module net.hpack

import net.http
import core.bytes
import core.datatype.HashMap
import crypto.hashing

type HpackError(message: String)

# ── RFC 7541 Appendix B: canonical Huffman code table ────────────────────

type HuffmanEntry(code: Int, len: Int)

fn huffman_entry(sym: Int) -> HuffmanEntry
    match sym
        0 => return HuffmanEntry(8184, 13)
        1 => return HuffmanEntry(8388568, 23)
        2 => return HuffmanEntry(268435426, 28)
        3 => return HuffmanEntry(268435427, 28)
        4 => return HuffmanEntry(268435428, 28)
        5 => return HuffmanEntry(268435429, 28)
        6 => return HuffmanEntry(268435430, 28)
        7 => return HuffmanEntry(268435431, 28)
        8 => return HuffmanEntry(268435432, 28)
        9 => return HuffmanEntry(16777194, 24)
        10 => return HuffmanEntry(1073741820, 30)
        11 => return HuffmanEntry(268435433, 28)
        12 => return HuffmanEntry(268435434, 28)
        13 => return HuffmanEntry(1073741821, 30)
        14 => return HuffmanEntry(268435435, 28)
        15 => return HuffmanEntry(268435436, 28)
        16 => return HuffmanEntry(268435437, 28)
        17 => return HuffmanEntry(268435438, 28)
        18 => return HuffmanEntry(268435439, 28)
        19 => return HuffmanEntry(268435440, 28)
        20 => return HuffmanEntry(268435441, 28)
        21 => return HuffmanEntry(268435442, 28)
        22 => return HuffmanEntry(1073741822, 30)
        23 => return HuffmanEntry(268435443, 28)
        24 => return HuffmanEntry(268435444, 28)
        25 => return HuffmanEntry(268435445, 28)
        26 => return HuffmanEntry(268435446, 28)
        27 => return HuffmanEntry(268435447, 28)
        28 => return HuffmanEntry(268435448, 28)
        29 => return HuffmanEntry(268435449, 28)
        30 => return HuffmanEntry(268435450, 28)
        31 => return HuffmanEntry(268435451, 28)
        32 => return HuffmanEntry(20, 6)
        33 => return HuffmanEntry(1016, 10)
        34 => return HuffmanEntry(1017, 10)
        35 => return HuffmanEntry(4090, 12)
        36 => return HuffmanEntry(8185, 13)
        37 => return HuffmanEntry(21, 6)
        38 => return HuffmanEntry(248, 8)
        39 => return HuffmanEntry(2042, 11)
        40 => return HuffmanEntry(1018, 10)
        41 => return HuffmanEntry(1019, 10)
        42 => return HuffmanEntry(249, 8)
        43 => return HuffmanEntry(2043, 11)
        44 => return HuffmanEntry(250, 8)
        45 => return HuffmanEntry(22, 6)
        46 => return HuffmanEntry(23, 6)
        47 => return HuffmanEntry(24, 6)
        48 => return HuffmanEntry(0, 5)
        49 => return HuffmanEntry(1, 5)
        50 => return HuffmanEntry(2, 5)
        51 => return HuffmanEntry(25, 6)
        52 => return HuffmanEntry(26, 6)
        53 => return HuffmanEntry(27, 6)
        54 => return HuffmanEntry(28, 6)
        55 => return HuffmanEntry(29, 6)
        56 => return HuffmanEntry(30, 6)
        57 => return HuffmanEntry(31, 6)
        58 => return HuffmanEntry(92, 7)
        59 => return HuffmanEntry(251, 8)
        60 => return HuffmanEntry(32764, 15)
        61 => return HuffmanEntry(32, 6)
        62 => return HuffmanEntry(4091, 12)
        63 => return HuffmanEntry(1020, 10)
        64 => return HuffmanEntry(8186, 13)
        65 => return HuffmanEntry(33, 6)
        66 => return HuffmanEntry(93, 7)
        67 => return HuffmanEntry(94, 7)
        68 => return HuffmanEntry(95, 7)
        69 => return HuffmanEntry(96, 7)
        70 => return HuffmanEntry(97, 7)
        71 => return HuffmanEntry(98, 7)
        72 => return HuffmanEntry(99, 7)
        73 => return HuffmanEntry(100, 7)
        74 => return HuffmanEntry(101, 7)
        75 => return HuffmanEntry(102, 7)
        76 => return HuffmanEntry(103, 7)
        77 => return HuffmanEntry(104, 7)
        78 => return HuffmanEntry(105, 7)
        79 => return HuffmanEntry(106, 7)
        80 => return HuffmanEntry(107, 7)
        81 => return HuffmanEntry(108, 7)
        82 => return HuffmanEntry(109, 7)
        83 => return HuffmanEntry(110, 7)
        84 => return HuffmanEntry(111, 7)
        85 => return HuffmanEntry(112, 7)
        86 => return HuffmanEntry(113, 7)
        87 => return HuffmanEntry(114, 7)
        88 => return HuffmanEntry(252, 8)
        89 => return HuffmanEntry(115, 7)
        90 => return HuffmanEntry(253, 8)
        91 => return HuffmanEntry(8187, 13)
        92 => return HuffmanEntry(524272, 19)
        93 => return HuffmanEntry(8188, 13)
        94 => return HuffmanEntry(16380, 14)
        95 => return HuffmanEntry(34, 6)
        96 => return HuffmanEntry(32765, 15)
        97 => return HuffmanEntry(3, 5)
        98 => return HuffmanEntry(35, 6)
        99 => return HuffmanEntry(4, 5)
        100 => return HuffmanEntry(36, 6)
        101 => return HuffmanEntry(5, 5)
        102 => return HuffmanEntry(37, 6)
        103 => return HuffmanEntry(38, 6)
        104 => return HuffmanEntry(39, 6)
        105 => return HuffmanEntry(6, 5)
        106 => return HuffmanEntry(116, 7)
        107 => return HuffmanEntry(117, 7)
        108 => return HuffmanEntry(40, 6)
        109 => return HuffmanEntry(41, 6)
        110 => return HuffmanEntry(42, 6)
        111 => return HuffmanEntry(7, 5)
        112 => return HuffmanEntry(43, 6)
        113 => return HuffmanEntry(118, 7)
        114 => return HuffmanEntry(44, 6)
        115 => return HuffmanEntry(8, 5)
        116 => return HuffmanEntry(9, 5)
        117 => return HuffmanEntry(45, 6)
        118 => return HuffmanEntry(119, 7)
        119 => return HuffmanEntry(120, 7)
        120 => return HuffmanEntry(121, 7)
        121 => return HuffmanEntry(122, 7)
        122 => return HuffmanEntry(123, 7)
        123 => return HuffmanEntry(32766, 15)
        124 => return HuffmanEntry(2044, 11)
        125 => return HuffmanEntry(16381, 14)
        126 => return HuffmanEntry(8189, 13)
        127 => return HuffmanEntry(268435452, 28)
        128 => return HuffmanEntry(1048550, 20)
        129 => return HuffmanEntry(4194258, 22)
        130 => return HuffmanEntry(1048551, 20)
        131 => return HuffmanEntry(1048552, 20)
        132 => return HuffmanEntry(4194259, 22)
        133 => return HuffmanEntry(4194260, 22)
        134 => return HuffmanEntry(4194261, 22)
        135 => return HuffmanEntry(8388569, 23)
        136 => return HuffmanEntry(4194262, 22)
        137 => return HuffmanEntry(8388570, 23)
        138 => return HuffmanEntry(8388571, 23)
        139 => return HuffmanEntry(8388572, 23)
        140 => return HuffmanEntry(8388573, 23)
        141 => return HuffmanEntry(8388574, 23)
        142 => return HuffmanEntry(16777195, 24)
        143 => return HuffmanEntry(8388575, 23)
        144 => return HuffmanEntry(16777196, 24)
        145 => return HuffmanEntry(16777197, 24)
        146 => return HuffmanEntry(4194263, 22)
        147 => return HuffmanEntry(8388576, 23)
        148 => return HuffmanEntry(16777198, 24)
        149 => return HuffmanEntry(8388577, 23)
        150 => return HuffmanEntry(8388578, 23)
        151 => return HuffmanEntry(8388579, 23)
        152 => return HuffmanEntry(8388580, 23)
        153 => return HuffmanEntry(2097116, 21)
        154 => return HuffmanEntry(4194264, 22)
        155 => return HuffmanEntry(8388581, 23)
        156 => return HuffmanEntry(4194265, 22)
        157 => return HuffmanEntry(8388582, 23)
        158 => return HuffmanEntry(8388583, 23)
        159 => return HuffmanEntry(16777199, 24)
        160 => return HuffmanEntry(4194266, 22)
        161 => return HuffmanEntry(2097117, 21)
        162 => return HuffmanEntry(1048553, 20)
        163 => return HuffmanEntry(4194267, 22)
        164 => return HuffmanEntry(4194268, 22)
        165 => return HuffmanEntry(8388584, 23)
        166 => return HuffmanEntry(8388585, 23)
        167 => return HuffmanEntry(2097118, 21)
        168 => return HuffmanEntry(8388586, 23)
        169 => return HuffmanEntry(4194269, 22)
        170 => return HuffmanEntry(4194270, 22)
        171 => return HuffmanEntry(16777200, 24)
        172 => return HuffmanEntry(2097119, 21)
        173 => return HuffmanEntry(4194271, 22)
        174 => return HuffmanEntry(8388587, 23)
        175 => return HuffmanEntry(8388588, 23)
        176 => return HuffmanEntry(2097120, 21)
        177 => return HuffmanEntry(2097121, 21)
        178 => return HuffmanEntry(4194272, 22)
        179 => return HuffmanEntry(2097122, 21)
        180 => return HuffmanEntry(8388589, 23)
        181 => return HuffmanEntry(4194273, 22)
        182 => return HuffmanEntry(8388590, 23)
        183 => return HuffmanEntry(8388591, 23)
        184 => return HuffmanEntry(1048554, 20)
        185 => return HuffmanEntry(4194274, 22)
        186 => return HuffmanEntry(4194275, 22)
        187 => return HuffmanEntry(4194276, 22)
        188 => return HuffmanEntry(8388592, 23)
        189 => return HuffmanEntry(4194277, 22)
        190 => return HuffmanEntry(4194278, 22)
        191 => return HuffmanEntry(8388593, 23)
        192 => return HuffmanEntry(67108832, 26)
        193 => return HuffmanEntry(67108833, 26)
        194 => return HuffmanEntry(1048555, 20)
        195 => return HuffmanEntry(524273, 19)
        196 => return HuffmanEntry(4194279, 22)
        197 => return HuffmanEntry(8388594, 23)
        198 => return HuffmanEntry(4194280, 22)
        199 => return HuffmanEntry(33554412, 25)
        200 => return HuffmanEntry(67108834, 26)
        201 => return HuffmanEntry(67108835, 26)
        202 => return HuffmanEntry(67108836, 26)
        203 => return HuffmanEntry(134217694, 27)
        204 => return HuffmanEntry(134217695, 27)
        205 => return HuffmanEntry(67108837, 26)
        206 => return HuffmanEntry(16777201, 24)
        207 => return HuffmanEntry(33554413, 25)
        208 => return HuffmanEntry(524274, 19)
        209 => return HuffmanEntry(2097123, 21)
        210 => return HuffmanEntry(67108838, 26)
        211 => return HuffmanEntry(134217696, 27)
        212 => return HuffmanEntry(134217697, 27)
        213 => return HuffmanEntry(67108839, 26)
        214 => return HuffmanEntry(134217698, 27)
        215 => return HuffmanEntry(16777202, 24)
        216 => return HuffmanEntry(2097124, 21)
        217 => return HuffmanEntry(2097125, 21)
        218 => return HuffmanEntry(67108840, 26)
        219 => return HuffmanEntry(67108841, 26)
        220 => return HuffmanEntry(268435453, 28)
        221 => return HuffmanEntry(134217699, 27)
        222 => return HuffmanEntry(134217700, 27)
        223 => return HuffmanEntry(134217701, 27)
        224 => return HuffmanEntry(1048556, 20)
        225 => return HuffmanEntry(16777203, 24)
        226 => return HuffmanEntry(1048557, 20)
        227 => return HuffmanEntry(2097126, 21)
        228 => return HuffmanEntry(4194281, 22)
        229 => return HuffmanEntry(2097127, 21)
        230 => return HuffmanEntry(2097128, 21)
        231 => return HuffmanEntry(8388595, 23)
        232 => return HuffmanEntry(4194282, 22)
        233 => return HuffmanEntry(4194283, 22)
        234 => return HuffmanEntry(33554414, 25)
        235 => return HuffmanEntry(33554415, 25)
        236 => return HuffmanEntry(16777204, 24)
        237 => return HuffmanEntry(16777205, 24)
        238 => return HuffmanEntry(67108842, 26)
        239 => return HuffmanEntry(8388596, 23)
        240 => return HuffmanEntry(67108843, 26)
        241 => return HuffmanEntry(134217702, 27)
        242 => return HuffmanEntry(67108844, 26)
        243 => return HuffmanEntry(67108845, 26)
        244 => return HuffmanEntry(134217703, 27)
        245 => return HuffmanEntry(134217704, 27)
        246 => return HuffmanEntry(134217705, 27)
        247 => return HuffmanEntry(134217706, 27)
        248 => return HuffmanEntry(134217707, 27)
        249 => return HuffmanEntry(268435454, 28)
        250 => return HuffmanEntry(134217708, 27)
        251 => return HuffmanEntry(134217709, 27)
        252 => return HuffmanEntry(134217710, 27)
        253 => return HuffmanEntry(134217711, 27)
        254 => return HuffmanEntry(134217712, 27)
        255 => return HuffmanEntry(67108846, 26)
        256 => return HuffmanEntry(1073741823, 30)
        _ => return HuffmanEntry(0, 0)

fn build_huffman_decode_table() -> HashMap(Int, Int)
    HashMap(Int, Int): tbl = HashMap(hasher: fn(k) => crypto.hashing.hash_int(k), index: core.datatype.HashMap.empty_index(1024), keys: [], vals: [], count: 0, cap: 1024)
    Int: sym = 0
    loop
        match sym > 256
            true => break
            false => ()
        HuffmanEntry: he = huffman_entry(sym)
        Int: key = (he.len << 30) | he.code
        tbl.set(key, sym)
        sym = sym + 1
    return tbl

# Huffman-encodes `data` per RFC 7541 §5.2 — MSB-first bit packing, final
# partial byte padded with 1-bits (always a valid prefix of EOS, since
# EOS's own code is all 1s).
public sync fn huffman_encode(data: Array(Byte)) -> Array(Byte)
    Array(Byte): out = []
    Int: acc = 0
    Int: nbits = 0
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false => ()
        Int: b = data.get(i) as Int
        HuffmanEntry: he = huffman_entry(b)
        Int: code = he.code
        Int: clen = he.len
        Int: remaining = clen
        loop
            match remaining == 0
                true => break
                false => ()
            Int: bit = (code >> (remaining - 1)) & 1
            acc = (acc << 1) | bit
            nbits = nbits + 1
            remaining = remaining - 1
            match nbits == 8
                true =>
                    out.append(acc as Byte)
                    acc = 0
                    nbits = 0
                false => ()
        i = i + 1
    match nbits > 0
        true =>
            Int: pad = 8 - nbits
            acc = (acc << pad) | ((1 << pad) - 1)
            out.append(acc as Byte)
        false => ()
    return out

# Huffman-decodes `data` per RFC 7541 §5.2. Errors (never crashes) on a
# code that never resolves within the maximum 30-bit code length, an
# encoded EOS symbol appearing mid-stream (only ever valid as trailing
# padding, never a real symbol), or trailing padding that isn't a valid
# EOS prefix — all cases a malicious/malformed peer could send.
public sync fn huffman_decode(data: Array(Byte)) -> Result(Array(Byte))
    HashMap(Int, Int): tbl = build_huffman_decode_table()
    Array(Byte): out = []
    Int: acc = 0
    Int: nbits = 0
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false => ()
        Int: byte_val = data.get(i) as Int
        Int: bitpos = 7
        loop
            match bitpos < 0
                true => break
                false => ()
            Int: bit = (byte_val >> bitpos) & 1
            acc = (acc << 1) | bit
            nbits = nbits + 1
            Int: key = (nbits << 30) | acc
            match tbl.get(key)
                Some(sym: Int) =>
                    match sym == 256
                        true => return Err(HpackError("Huffman data: unexpected EOS symbol mid-stream"))
                        false =>
                            out.append(sym as Byte)
                            acc = 0
                            nbits = 0
                None =>
                    match nbits > 30
                        true => return Err(HpackError("Huffman data: no matching code within 30 bits"))
                        false => ()
            bitpos = bitpos - 1
        i = i + 1
    match nbits >= 8
        true => return Err(HpackError("Huffman data: invalid padding (8+ leftover bits)"))
        false => ()
    match nbits > 0
        true =>
            Int: expected_pad = (1 << nbits) - 1
            match acc == expected_pad
                true => ()
                false => return Err(HpackError("Huffman data: trailing padding is not an EOS prefix"))
        false => ()
    return Ok(out)

# ── RFC 7541 §5.1: integer representation (N-bit prefix) ─────────────────

# `top_bits` are the flag bits already occupying the high (8-prefix_bits)
# bits of the first byte (e.g. 0x80 for an Indexed Header Field's leading
# 1, 0 for Literal-without-Indexing's leading 0000) — OR'd in directly,
# never shifted, since they're already in their final bit position.
public sync fn encode_int(value: Int, prefix_bits: Int, top_bits: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: max_prefix = (1 << prefix_bits) - 1
    match value < max_prefix
        true =>
            out.append((top_bits | value) as Byte)
            return out
        false => ()
    out.append((top_bits | max_prefix) as Byte)
    Int: remaining = value - max_prefix
    loop
        match remaining >= 128
            true =>
                out.append(((remaining % 128) | 128) as Byte)
                remaining = remaining / 128
            false =>
                out.append(remaining as Byte)
                break
    return out

type DecodedInt(value: Int, next_offset: Int)

public sync fn decode_int(data: Array(Byte), offset: Int, prefix_bits: Int) -> Result(DecodedInt)
    match offset >= data.len()
        true => return Err(HpackError("decode_int: truncated input"))
        false => ()
    Int: max_prefix = (1 << prefix_bits) - 1
    Int: first = (data.get(offset) as Int) & max_prefix
    match first < max_prefix
        true => return Ok(DecodedInt(first, offset + 1))
        false => ()
    Int: value = max_prefix
    Int: m = 0
    Int: pos = offset + 1
    loop
        match pos >= data.len()
            true => return Err(HpackError("decode_int: truncated continuation bytes"))
            false => ()
        Int: b = data.get(pos) as Int
        value = value + ((b & 127) << m)
        m = m + 7
        pos = pos + 1
        match m > 63
            true => return Err(HpackError("decode_int: integer too large"))
            false => ()
        match (b & 128) == 0
            true => return Ok(DecodedInt(value, pos))
            false => ()

# ── RFC 7541 §5.2: string literal representation ──────────────────────────

public sync fn encode_string(s: String, use_huffman: Bool) -> Array(Byte)
    Array(Byte): raw = core.bytes.from_string(s)
    match use_huffman
        true =>
            Array(Byte): huff = huffman_encode(raw)
            Array(Byte): out = encode_int(huff.len(), 7, 128)
            return out.concat(huff)
        false =>
            Array(Byte): out2 = encode_int(raw.len(), 7, 0)
            return out2.concat(raw)

type DecodedString(value: String, next_offset: Int)

public sync fn decode_string(data: Array(Byte), offset: Int) -> Result(DecodedString)
    match offset >= data.len()
        true => return Err(HpackError("decode_string: truncated input"))
        false => ()
    Int: h_bit = (data.get(offset) as Int) & 128
    DecodedInt: li = decode_int(data, offset, 7) bail
    Int: str_len = li.value
    Int: str_start = li.next_offset
    match str_start + str_len > data.len()
        true => return Err(HpackError("decode_string: truncated string data"))
        false => ()
    Array(Byte): raw = data.copy(str_start, str_start + str_len)
    match h_bit == 128
        true =>
            Array(Byte): decoded = huffman_decode(raw) bail
            return Ok(DecodedString(core.bytes.to_string(decoded), str_start + str_len))
        false =>
            return Ok(DecodedString(core.bytes.to_string(raw), str_start + str_len))

# ── RFC 7541 Appendix A: static table (61 entries) ────────────────────────

public fn static_table_entry(index: Int) -> Option(HttpHeader)
    match index
        1 => return Some(HttpHeader(":authority", ""))
        2 => return Some(HttpHeader(":method", "GET"))
        3 => return Some(HttpHeader(":method", "POST"))
        4 => return Some(HttpHeader(":path", "/"))
        5 => return Some(HttpHeader(":path", "/index.html"))
        6 => return Some(HttpHeader(":scheme", "http"))
        7 => return Some(HttpHeader(":scheme", "https"))
        8 => return Some(HttpHeader(":status", "200"))
        9 => return Some(HttpHeader(":status", "204"))
        10 => return Some(HttpHeader(":status", "206"))
        11 => return Some(HttpHeader(":status", "304"))
        12 => return Some(HttpHeader(":status", "400"))
        13 => return Some(HttpHeader(":status", "404"))
        14 => return Some(HttpHeader(":status", "500"))
        15 => return Some(HttpHeader("accept-charset", ""))
        16 => return Some(HttpHeader("accept-encoding", "gzip, deflate"))
        17 => return Some(HttpHeader("accept-language", ""))
        18 => return Some(HttpHeader("accept-ranges", ""))
        19 => return Some(HttpHeader("accept", ""))
        20 => return Some(HttpHeader("access-control-allow-origin", ""))
        21 => return Some(HttpHeader("age", ""))
        22 => return Some(HttpHeader("allow", ""))
        23 => return Some(HttpHeader("authorization", ""))
        24 => return Some(HttpHeader("cache-control", ""))
        25 => return Some(HttpHeader("content-disposition", ""))
        26 => return Some(HttpHeader("content-encoding", ""))
        27 => return Some(HttpHeader("content-language", ""))
        28 => return Some(HttpHeader("content-length", ""))
        29 => return Some(HttpHeader("content-location", ""))
        30 => return Some(HttpHeader("content-range", ""))
        31 => return Some(HttpHeader("content-type", ""))
        32 => return Some(HttpHeader("cookie", ""))
        33 => return Some(HttpHeader("date", ""))
        34 => return Some(HttpHeader("etag", ""))
        35 => return Some(HttpHeader("expect", ""))
        36 => return Some(HttpHeader("expires", ""))
        37 => return Some(HttpHeader("from", ""))
        38 => return Some(HttpHeader("host", ""))
        39 => return Some(HttpHeader("if-match", ""))
        40 => return Some(HttpHeader("if-modified-since", ""))
        41 => return Some(HttpHeader("if-none-match", ""))
        42 => return Some(HttpHeader("if-range", ""))
        43 => return Some(HttpHeader("if-unmodified-since", ""))
        44 => return Some(HttpHeader("last-modified", ""))
        45 => return Some(HttpHeader("link", ""))
        46 => return Some(HttpHeader("location", ""))
        47 => return Some(HttpHeader("max-forwards", ""))
        48 => return Some(HttpHeader("proxy-authenticate", ""))
        49 => return Some(HttpHeader("proxy-authorization", ""))
        50 => return Some(HttpHeader("range", ""))
        51 => return Some(HttpHeader("referer", ""))
        52 => return Some(HttpHeader("refresh", ""))
        53 => return Some(HttpHeader("retry-after", ""))
        54 => return Some(HttpHeader("server", ""))
        55 => return Some(HttpHeader("set-cookie", ""))
        56 => return Some(HttpHeader("strict-transport-security", ""))
        57 => return Some(HttpHeader("transfer-encoding", ""))
        58 => return Some(HttpHeader("user-agent", ""))
        59 => return Some(HttpHeader("vary", ""))
        60 => return Some(HttpHeader("via", ""))
        61 => return Some(HttpHeader("www-authenticate", ""))
        _ => return None

fn static_index_of_name_value(name: String, value: String) -> Option(Int)
    Int: i = 1
    loop
        match i > 61
            true => return None
            false => ()
        match static_table_entry(i)
            Some(e: HttpHeader) =>
                match e.name == name and e.value == value
                    true => return Some(i)
                    false => ()
            None => ()
        i = i + 1

fn static_index_of_name(name: String) -> Option(Int)
    Int: i = 1
    loop
        match i > 61
            true => return None
            false => ()
        match static_table_entry(i)
            Some(e: HttpHeader) =>
                match e.name == name
                    true => return Some(i)
                    false => ()
            None => ()
        i = i + 1

# ── RFC 7541 §2.3.2, §4: dynamic table ────────────────────────────────────
#
# Newest entry lives at entries[0] (index 1 in HPACK terms) — the
# opposite storage order from golang.org/x/net/http2/hpack's own
# oldest-at-[0] table (see that package's own comment on why: it amortizes
# insertion as an append instead of a prepend) — chosen here instead
# because Leonardo's Array(T) has no prepend-in-place primitive, so
# "newest-at-front" is the version that needs a full copy either way;
# keeping index 1 = entries[0] directly, with no reversal arithmetic at
# every single lookup, is the simpler trade for this SDK's scope.
public interface DynamicTable
    Array(HttpHeader): entries
    Int: max_size
    Int: cur_size

    # RFC 7541 §4.1: an entry's size is name+value length plus 32 bytes
    # of accounting overhead (not the actual encoding size) — a deliberate
    # constant baked into the spec itself, not something this
    # implementation invented.
    public sync fn insert(h: HttpHeader) -> ()
        Int: entry_size = h.name.len() + h.value.len() + 32
        # §4.4: an entry larger than the whole table empties it instead
        # of being partially inserted.
        match entry_size > max_size
            true =>
                entries = []
                cur_size = 0
                return ()
            false => ()
        # Array(HttpHeader) has no generic .copy()/.concat() (struct
        # elements need element-wise cloning, not yet supported for
        # arbitrary `type`s) — same manual get()/append() rebuild
        # net.http_server.leo's extract_range() already uses for the
        # same reason. Walk from the front (newest-first), keeping
        # existing entries until the new entry plus survivors would
        # exceed max_size, then rebuild fresh with the new entry first.
        Int: keep = 0
        Int: total = entry_size
        loop
            match keep >= entries.len()
                true => break
                false => ()
            HttpHeader: e = entries.get(keep)
            Int: e_size = e.name.len() + e.value.len() + 32
            match total + e_size > max_size
                true => break
                false => ()
            total = total + e_size
            keep = keep + 1
        Array(HttpHeader): fresh = Array.with_capacity(keep + 1)
        fresh.append(h)
        Int: i = 0
        loop
            match i >= keep
                true => break
                false => ()
            fresh.append(entries.get(i))
            i = i + 1
        entries = fresh
        cur_size = total
        return ()

    # 1-based HPACK dynamic-table index (index 62 in the combined table
    # is dynamic-table index 1) — caller subtracts the static table's 61.
    public sync fn get(index: Int) -> Option(HttpHeader)
        match index < 1 or index > entries.len()
            true => return None
            false => ()
        return Some(entries.get(index - 1))

    # RFC 7541 §6.3 / §4.2: a peer can shrink (or grow, up to whatever
    # SETTINGS_HEADER_TABLE_SIZE this connection negotiated) the table at
    # any point mid-stream — evicts from the oldest until it fits.
    public sync fn set_max_size(n: Int) -> ()
        max_size = n
        Int: keep = entries.len()
        loop
            match keep == 0
                true => break
                false => ()
            match cur_size <= max_size
                true => break
                false => ()
            HttpHeader: victim = entries.get(keep - 1)
            cur_size = cur_size - (victim.name.len() + victim.value.len() + 32)
            keep = keep - 1
        match keep == entries.len()
            true => return ()
            false => ()
        Array(HttpHeader): fresh = Array.with_capacity(keep)
        Int: i = 0
        loop
            match i >= keep
                true => break
                false => ()
            fresh.append(entries.get(i))
            i = i + 1
        entries = fresh
        return ()

    # ── Encoder-side dynamic-table lookups (mirror of the module-level
    # static_index_of_* functions above, scanning this table's own
    # private `entries` instead of the static table — must live here,
    # not as free functions, since `entries` is private even to other
    # functions in this same module; see CLAUDE.md's interface-field-
    # privacy rule). Combined-table index (61 + position), so callers
    # never need to add 61 themselves, matching `lookup_index`'s own
    # combined-index convention on the decode side. ─────────────────────

    public sync fn index_of_name_value(name: String, value: String) -> Option(Int)
        Int: i = 0
        Int: n = entries.len()
        loop
            match i >= n
                true => return None
                false => ()
            HttpHeader: e = entries.get(i)
            match e.name == name and e.value == value
                true => return Some(61 + i + 1)
                false => ()
            i = i + 1

    public sync fn index_of_name(name: String) -> Option(Int)
        Int: i = 0
        Int: n = entries.len()
        loop
            match i >= n
                true => return None
                false => ()
            HttpHeader: e = entries.get(i)
            match e.name == name
                true => return Some(61 + i + 1)
                false => ()
            i = i + 1

public fn new_dynamic_table(max_size: Int) -> DynamicTable
    return DynamicTable([], max_size, 0)

fn lookup_index(index: Int, dyn: DynamicTable) -> Option(HttpHeader)
    match index <= 61
        true => return static_table_entry(index)
        false => return dyn.get(index - 61)

# ── Header field representations (RFC 7541 §6) ────────────────────────────

type LiteralResult(header: HttpHeader, next_offset: Int)

fn decode_literal(data: Array(Byte), pos: Int, prefix_bits: Int, dyn: DynamicTable) -> Result(LiteralResult)
    DecodedInt: di = decode_int(data, pos, prefix_bits) bail
    Int: name_index = di.value
    Int: after_index = di.next_offset
    match name_index == 0
        true =>
            DecodedString: name_ds = decode_string(data, after_index) bail
            DecodedString: val_ds = decode_string(data, name_ds.next_offset) bail
            return Ok(LiteralResult(HttpHeader(name_ds.value, val_ds.value), val_ds.next_offset))
        false =>
            match lookup_index(name_index, dyn)
                None => return Err(HpackError("literal header field: name index out of range"))
                Some(existing: HttpHeader) =>
                    DecodedString: val_ds2 = decode_string(data, after_index) bail
                    return Ok(LiteralResult(HttpHeader(existing.name, val_ds2.value), val_ds2.next_offset))

# Decodes a complete HEADERS-frame-payload-worth of HPACK-encoded header
# fields (after any CONTINUATION frames have already been reassembled
# into one contiguous byte block by the caller — see net.http2). Every
# representation type a real client can send is handled; a peer's
# dynamic-table-size-update is applied to `dyn` in place, exactly as
# RFC 7541 §4.2 requires (it's a signal about the table, not itself a
# header field — never appended to the returned array).
public fn decode_header_block(data: Array(Byte), dyn: DynamicTable) -> Result(Array(HttpHeader))
    Array(HttpHeader): out = []
    Int: pos = 0
    Int: n = data.len()
    loop
        match pos >= n
            true => break
            false => ()
        Int: b = data.get(pos) as Int
        match (b & 128) == 128
            true =>
                # Indexed Header Field (§6.1): 1xxxxxxx, 7-bit prefix
                DecodedInt: di = decode_int(data, pos, 7) bail
                match di.value == 0
                    true => return Err(HpackError("indexed header field: index 0 is invalid"))
                    false => ()
                match lookup_index(di.value, dyn)
                    None => return Err(HpackError("indexed header field: index out of range"))
                    Some(h: HttpHeader) =>
                        out.append(h)
                        pos = di.next_offset
            false =>
                match (b & 64) == 64
                    true =>
                        # Literal Header Field with Incremental Indexing
                        # (§6.2.1): 01xxxxxx, 6-bit prefix — inserted into
                        # the dynamic table after being emitted.
                        LiteralResult: lr = decode_literal(data, pos, 6, dyn) bail
                        out.append(lr.header)
                        dyn.insert(lr.header)
                        pos = lr.next_offset
                    false =>
                        match (b & 32) == 32
                            true =>
                                # Dynamic Table Size Update (§6.3):
                                # 001xxxxx, 5-bit prefix.
                                DecodedInt: di2 = decode_int(data, pos, 5) bail
                                dyn.set_max_size(di2.value)
                                pos = di2.next_offset
                            false =>
                                # Literal Header Field without Indexing
                                # (§6.2.2, 0000xxxx) and Literal Header
                                # Field Never Indexed (§6.2.3, 0001xxxx)
                                # both use a 4-bit prefix and decode
                                # identically — the only difference is a
                                # re-forwarding hint this server (which
                                # has no further HPACK hop to honor) has
                                # no use for.
                                LiteralResult: lr2 = decode_literal(data, pos, 4, dyn) bail
                                out.append(lr2.header)
                                pos = lr2.next_offset
    return Ok(out)

# Encodes `headers` against `dyn` — the CALLER's own connection-scoped
# encoder-side dynamic table (a separate instance from whatever table
# this same connection's decoder uses for INCOMING header blocks — HPACK
# requires each direction to maintain its own independent table, kept in
# sync with the corresponding table on the peer's end purely by both
# sides having encoded/decoded the identical sequence of incrementally-
# indexed entries; see `net.http2.handle_connection`'s own `enc_dyn`).
#
# Prefers, in order: an exact name+value hit in the static OR dynamic
# table → Indexed Header Field (§6.1, one byte for anything in the
# static table's first 15 entries). Otherwise, Literal Header Field with
# Incremental Indexing (§6.2.1) — using the static/dynamic table's index
# for the name when there's a name-only hit, or a literal name when
# there isn't — and inserts the new entry into `dyn` so a REPEATED header
# (overwhelmingly the common case for HTTP/2 request/response sets:
# ":method", "content-type", "server", repeated custom headers across a
# connection's many requests/responses, ...) indexes on every occurrence
# after the first. This was previously always Literal WITHOUT Indexing
# (§6.2.2) specifically to avoid this encoder needing to track a dynamic
# table at all — correct and fully interoperable (every compliant
# decoder must support literal-without-indexing regardless, it's not
# optional), but a real, avoidable compression-ratio cost paid on every
# single header of every single message. `HttpHeader` carries no
# never-index hint (RFC 7541 §6.2.3's `Literal Header Field Never
# Indexed`, for genuinely sensitive one-off values e.g. bearer tokens),
# so this v1 policy always indexes a fresh name+value pair — no different
# from what most minimal HPACK encoders default to.
public fn encode_header_block(headers: Array(HttpHeader), dyn: DynamicTable) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = headers.len()
    loop
        match i >= n
            true => break
            false => ()
        out = out.concat(encode_one_header(headers.get(i), dyn))
        i = i + 1
    return out

fn encode_one_header(h: HttpHeader, dyn: DynamicTable) -> Array(Byte)
    match static_index_of_name_value(h.name, h.value)
        Some(idx: Int) =>
            return encode_int(idx, 7, 128)
        None =>
            match dyn.index_of_name_value(h.name, h.value)
                Some(didx: Int) =>
                    return encode_int(didx, 7, 128)
                None =>
                    return encode_one_header_incremental(h, dyn)

# Literal Header Field with Incremental Indexing (§6.2.1): 01xxxxxx,
# 6-bit prefix, name-index-or-literal + value, always Huffman-coded.
# Inserts `h` into `dyn` afterward, mirroring exactly what the decoder on
# the peer's end does when it receives this same representation
# (`decode_header_block`'s own `dyn.insert(lr.header)`) — the two tables
# only stay synchronized because both sides make the identical insert.
fn encode_one_header_incremental(h: HttpHeader, dyn: DynamicTable) -> Array(Byte)
    Array(Byte): out = []
    match static_index_of_name(h.name)
        Some(name_idx: Int) =>
            out = encode_int(name_idx, 6, 64)
        None =>
            match dyn.index_of_name(h.name)
                Some(dname_idx: Int) =>
                    out = encode_int(dname_idx, 6, 64)
                None =>
                    out = encode_int(0, 6, 64)
                    out = out.concat(encode_string(h.name, true))
    out = out.concat(encode_string(h.value, true))
    dyn.insert(h)
    return out
