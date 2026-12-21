# crypto.hmac — HMAC-SHA256 (RFC 2104), written in pure Leonardo on top
# of crypto.hashing.sha256.
#
# Unlike crypto.signing's Ed25519 (kept as an OpenSSL FFI wrapper —
# constant-time elliptic-curve arithmetic is a genuine security-risk
# class to hand-roll), HMAC is just two hash calls over XOR-padded keys —
# no curve math, no timing-sensitive comparisons beyond what a
# byte-for-byte SHA-256 already has. Straightforward enough to write
# directly in Leonardo, same as SHA-256 itself (crypto.hashing.leo) and
# per "Leonardo prima, C solo se irriducibile" (CLAUDE.md).
#
# The one caller today is crypto.hkdf (RFC 5869's Extract/Expand are
# both defined directly in terms of HMAC-SHA256) — net.webpush's whole
# key-derivation chain (RFC 8291) bottoms out here.
module crypto.hmac

import crypto.hashing

const Int: BLOCK_SIZE = 64

# HMAC-SHA256(key, msg) — key of any length (per RFC 2104 §2: longer
# than the block size is itself hashed down first, shorter is
# zero-padded up).
public fn hmac_sha256(key: Array(Byte), msg: Array(Byte)) -> Array(Byte)
    Array(Byte): k = normalize_key(key)
    Array(Byte): ipad = xor_pad(k, 54)
    Array(Byte): opad = xor_pad(k, 92)
    Array(Byte): inner = crypto.hashing.sha256(ipad.concat(msg))
    return crypto.hashing.sha256(opad.concat(inner))

fn normalize_key(key: Array(Byte)) -> Array(Byte)
    match key.len() > BLOCK_SIZE
        true  => return pad_to_block(crypto.hashing.sha256(key))
        false => return pad_to_block(key)

fn pad_to_block(key: Array(Byte)) -> Array(Byte)
    Array(Byte): out = key.copy(0, key.len())
    loop
        match out.len() >= BLOCK_SIZE
            true  => break
            false => out.append(0 as Byte)
    return out

# XORs every byte of a (already block-sized) key against the constant
# `b` (0x36 for ipad, 0x5c for opad).
fn xor_pad(key: Array(Byte), b: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    Int: n = key.len()
    loop
        match i >= n
            true => break
            false =>
                Int: kb = key.get(i) as Int
                out.append((kb ^ b) as Byte)
                i = i + 1
    return out
