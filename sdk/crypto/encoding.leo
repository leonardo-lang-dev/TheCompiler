# crypto.encoding — hex and base64 encode/decode, written in Leonardo.
#
# The most commonly needed binary-safe transport primitive, and one
# no SDK module has provided until now: JSON/HTTP payloads carrying
# binary data (hashes, keys, file contents) need a text-safe encoding,
# and core.json/net.http both stop at String — this fills that gap,
# complementing crypto.hashing (whose digests are Int, but a real
# caller usually wants a hex string to print/transmit, not a raw Int).
#
# All functions are sync — pure arithmetic over Array(Byte)/String,
# same cost class as crypto.hashing's own key-hash functions, not a
# schedulable digest.
#
# Byte <-> Int conversions use the standard casts (Byte -> Int
# zero-extends to 0-255; Int -> Byte truncates mod 256) — see
# docs/cast-table.md.
#
# base64url (RFC 4648 §5: '-'/'_' alphabet, no '=' padding) added for
# net.webpush — VAPID JWTs and Web Push subscription keys (p256dh, auth)
# are base64url throughout, never standard base64. Kept as separate
# functions rather than a padding/alphabet flag on the existing
# to_base64/from_base64: the two encodings appear in the same program
# for genuinely different reasons (compress.leo's wire format wants
# standard base64, VAPID wants url-safe), so a shared flag would just
# move the "which one did I mean" mistake from the function name into a
# boolean argument at every call site.
module crypto.encoding

import core.bytes

# ── Hex ──────────────────────────────────────────────────────────────

public sync fn to_hex(data: Array(Byte)) -> String
    Array(Byte): acc = []
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false =>
                Int: b = data.get(i) as Int
                acc.append(hex_char((b >> 4) & 15) as Byte)
                acc.append(hex_char(b & 15) as Byte)
                i = i + 1
    return core.bytes.to_string(acc)

# Ignores a trailing odd character (a malformed input); every full pair
# of hex digits is decoded.
public sync fn from_hex(s: String) -> Array(Byte)
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i + 2 > n
            true => break
            false =>
                Int: hi = hex_value(s.byte_at(i))
                Int: lo = hex_value(s.byte_at(i + 1))
                acc.append(((hi << 4) | lo) as Byte)
                i = i + 2
    return acc

sync fn hex_char(nibble: Int) -> Int
    match nibble < 10
        true  => return 48 + nibble
        false => return 87 + nibble

# Unknown/invalid characters decode as 0 rather than raising — matches
# from_base64's own leniency below (both are best-effort decoders, not
# validators; a strict variant can be added later if a caller needs one).
# Public so other modules decoding individual hex-digit pairs (e.g.
# net.http_server.percent_decode's "%XX" escapes) can reuse the same
# single-nibble logic instead of re-deriving it.
public sync fn hex_value(c: Int) -> Int
    return when
        c >= 48 and c <= 57 => c - 48
        c >= 97 and c <= 102 => c - 87
        c >= 65 and c <= 70 => c - 55
        _ => 0

# ── Base64 (standard alphabet, '+'/'/' , '=' padding) ────────────────

public sync fn to_base64(data: Array(Byte)) -> String
    Int: n = data.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i + 3 <= n
            true =>
                Int: b0 = data.get(i) as Int
                Int: b1 = data.get(i + 1) as Int
                Int: b2 = data.get(i + 2) as Int
                acc.append(base64_char((b0 >> 2) & 63) as Byte)
                acc.append(base64_char(((b0 & 3) << 4) | ((b1 >> 4) & 15)) as Byte)
                acc.append(base64_char(((b1 & 15) << 2) | ((b2 >> 6) & 3)) as Byte)
                acc.append(base64_char(b2 & 63) as Byte)
                i = i + 3
            false => break
    Int: remaining = n - i
    match remaining == 1
        true =>
            Int: b0 = data.get(i) as Int
            acc.append(base64_char((b0 >> 2) & 63) as Byte)
            acc.append(base64_char((b0 & 3) << 4) as Byte)
            acc.append(61 as Byte)
            acc.append(61 as Byte)
        false =>
            match remaining == 2
                true =>
                    Int: b0 = data.get(i) as Int
                    Int: b1 = data.get(i + 1) as Int
                    acc.append(base64_char((b0 >> 2) & 63) as Byte)
                    acc.append(base64_char(((b0 & 3) << 4) | ((b1 >> 4) & 15)) as Byte)
                    acc.append(base64_char((b1 & 15) << 2) as Byte)
                    acc.append(61 as Byte)
                false => ()
    return core.bytes.to_string(acc)

# Assumes well-formed input (length a multiple of 4, standard alphabet,
# '=' only as the last one or two characters) — the common case for
# data this SDK itself produces via to_base64(). A validating variant
# can be added later if a caller needs to reject malformed input rather
# than decode it best-effort.
public sync fn from_base64(s: String) -> Array(Byte)
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i + 4 > n
            true => break
            false =>
                Int: c0 = s.byte_at(i)
                Int: c1 = s.byte_at(i + 1)
                Int: c2 = s.byte_at(i + 2)
                Int: c3 = s.byte_at(i + 3)
                Int: v0 = base64_value(c0)
                Int: v1 = base64_value(c1)
                acc.append(((v0 << 2) | ((v1 >> 4) & 3)) as Byte)
                match c2 == 61
                    true => ()
                    false =>
                        Int: v2 = base64_value(c2)
                        acc.append((((v1 & 15) << 4) | ((v2 >> 2) & 15)) as Byte)
                        match c3 == 61
                            true => ()
                            false =>
                                Int: v3 = base64_value(c3)
                                acc.append((((v2 & 3) << 6) | v3) as Byte)
                i = i + 4
    return acc

sync fn base64_char(idx: Int) -> Int
    return when
        idx < 26 => 65 + idx
        idx < 52 => 97 + (idx - 26)
        idx < 62 => 48 + (idx - 52)
        idx == 62 => 43
        _ => 47

sync fn base64_value(c: Int) -> Int
    return when
        c >= 65 and c <= 90 => c - 65
        c >= 97 and c <= 122 => c - 97 + 26
        c >= 48 and c <= 57 => c - 48 + 52
        c == 43 => 62
        c == 47 => 63
        _ => 0

# ── Base64url (RFC 4648 §5 alphabet: '-'/'_' , no padding) ───────────

public sync fn to_base64url(data: Array(Byte)) -> String
    Int: n = data.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i + 3 <= n
            true =>
                Int: b0 = data.get(i) as Int
                Int: b1 = data.get(i + 1) as Int
                Int: b2 = data.get(i + 2) as Int
                acc.append(base64url_char((b0 >> 2) & 63) as Byte)
                acc.append(base64url_char(((b0 & 3) << 4) | ((b1 >> 4) & 15)) as Byte)
                acc.append(base64url_char(((b1 & 15) << 2) | ((b2 >> 6) & 3)) as Byte)
                acc.append(base64url_char(b2 & 63) as Byte)
                i = i + 3
            false => break
    Int: remaining = n - i
    match remaining == 1
        true =>
            Int: b0 = data.get(i) as Int
            acc.append(base64url_char((b0 >> 2) & 63) as Byte)
            acc.append(base64url_char((b0 & 3) << 4) as Byte)
        false =>
            match remaining == 2
                true =>
                    Int: b0 = data.get(i) as Int
                    Int: b1 = data.get(i + 1) as Int
                    acc.append(base64url_char((b0 >> 2) & 63) as Byte)
                    acc.append(base64url_char(((b0 & 3) << 4) | ((b1 >> 4) & 15)) as Byte)
                    acc.append(base64url_char((b1 & 15) << 2) as Byte)
                false => ()
    return core.bytes.to_string(acc)

# Accepts unpadded input (the only valid base64url shape — trailing
# groups of 2 or 3 characters, never 1); a malformed trailing single
# character is silently dropped rather than raised, the same
# best-effort leniency from_base64 already documents.
public sync fn from_base64url(s: String) -> Array(Byte)
    Int: n = s.len()
    Array(Byte): acc = []
    Int: i = 0
    loop
        match i + 4 <= n
            true =>
                Int: v0 = base64url_value(s.byte_at(i))
                Int: v1 = base64url_value(s.byte_at(i + 1))
                Int: v2 = base64url_value(s.byte_at(i + 2))
                Int: v3 = base64url_value(s.byte_at(i + 3))
                acc.append(((v0 << 2) | ((v1 >> 4) & 3)) as Byte)
                acc.append((((v1 & 15) << 4) | ((v2 >> 2) & 15)) as Byte)
                acc.append((((v2 & 3) << 6) | v3) as Byte)
                i = i + 4
            false => break
    Int: remaining = n - i
    match remaining == 2
        true =>
            Int: v0 = base64url_value(s.byte_at(i))
            Int: v1 = base64url_value(s.byte_at(i + 1))
            acc.append(((v0 << 2) | ((v1 >> 4) & 3)) as Byte)
        false =>
            match remaining == 3
                true =>
                    Int: v0 = base64url_value(s.byte_at(i))
                    Int: v1 = base64url_value(s.byte_at(i + 1))
                    Int: v2 = base64url_value(s.byte_at(i + 2))
                    acc.append(((v0 << 2) | ((v1 >> 4) & 3)) as Byte)
                    acc.append((((v1 & 15) << 4) | ((v2 >> 2) & 15)) as Byte)
                false => ()
    return acc

sync fn base64url_char(idx: Int) -> Int
    return when
        idx < 26 => 65 + idx
        idx < 52 => 97 + (idx - 26)
        idx < 62 => 48 + (idx - 52)
        idx == 62 => 45  # '-'
        _ => 95  # '_'

sync fn base64url_value(c: Int) -> Int
    return when
        c >= 65 and c <= 90 => c - 65
        c >= 97 and c <= 122 => c - 97 + 26
        c >= 48 and c <= 57 => c - 48 + 52
        c == 45 => 62  # '-'
        c == 95 => 63  # '_'
        _ => 0
