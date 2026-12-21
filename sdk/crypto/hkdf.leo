# crypto.hkdf — HKDF (RFC 5869), Extract and Expand, on top of
# crypto.hmac.hmac_sha256. Pure Leonardo — HKDF is HMAC composed with
# itself in a fixed pattern, no new cryptographic primitive to hand-roll
# beyond what crypto.hmac already provides.
#
# The one caller today is net.webpush: RFC 8291's entire key-derivation
# chain (ECDH shared secret -> IKM -> per-message CEK/NONCE) is HKDF-
# Extract/Expand end to end.
module crypto.hkdf

import crypto.hmac

const Int: HASH_LEN = 32

# HKDF-Extract(salt, IKM) -> PRK. An empty salt is normalized to
# HASH_LEN zero bytes, per RFC 5869 §2.2 — every real Web Push caller
# always supplies a real salt/auth_secret, but this keeps the primitive
# itself spec-complete rather than silently wrong for a caller that doesn't.
public fn extract(salt: Array(Byte), ikm: Array(Byte)) -> Array(Byte)
    return crypto.hmac.hmac_sha256(normalize_salt(salt), ikm)

fn normalize_salt(salt: Array(Byte)) -> Array(Byte)
    match salt.len() == 0
        true  => return zero_bytes(HASH_LEN)
        false => return salt

fn zero_bytes(n: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= n
            true  => break
            false =>
                out.append(0 as Byte)
                i = i + 1
    return out

# HKDF-Expand(PRK, info, L) -> OKM, L bytes. T(0) = "", T(i) =
# HMAC(PRK, T(i-1) || info || i) with i as a single byte counter
# (1..255 — RFC 5869 caps L at 255*HASH_LEN for exactly this reason;
# not enforced here since every real caller's L is small: 12-32 bytes).
public fn expand(prk: Array(Byte), info: Array(Byte), length: Int) -> Array(Byte)
    Array(Byte): okm = []
    Array(Byte): t = []
    Int: counter = 1
    loop
        match okm.len() >= length
            true => break
            false =>
                Array(Byte): input = []
                input = input.concat(t)
                input = input.concat(info)
                input.append((counter & 255) as Byte)
                t = crypto.hmac.hmac_sha256(prk, input)
                okm = okm.concat(t)
                counter = counter + 1
    return okm.copy(0, length)
