# crypto.aes_gcm — AES-128-GCM and AES-256-GCM authenticated encryption, plus a
# cryptographically-secure random-bytes primitive, via a thin FFI
# wrapper around OpenSSL (runtime/aes_gcm_ops.c). Same rationale as
# crypto.signing/crypto.ec_p256: authenticated-cipher correctness
# (nonce handling, tag verification order, timing) stays a wrapper
# around an audited native implementation rather than a pure-Leonardo
# reimplementation.
#
# Built for net.webpush: RFC 8291/8188's "aes128gcm" content coding is
# exactly this cipher; secure_random_bytes is RFC 8188's per-message
# 16-byte salt. Distinct from os.random (xorshift128+, explicitly NOT
# cryptographically secure) — see aes_gcm_ops.c's own header comment.
module crypto.aes_gcm

import runtime.core.ffi.AesGcm as AesGcm

# n cryptographically-secure random bytes.
public fn secure_random_bytes(n: Int) -> Array(Byte)
    return AesGcm.leo_secure_random_bytes(n)

# key must be 16 bytes, nonce 12 bytes. Returns ciphertext || 16-byte
# tag appended (RFC 8188's own wire format — never a separate value).
public fn encrypt(plaintext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    return AesGcm.leo_aes128gcm_encrypt(plaintext, key, nonce)

# Decrypts ciphertext || tag (as produced by encrypt). Returns an empty
# Array(Byte) on any authentication failure (tampered ciphertext, wrong
# key/nonce) rather than raising — callers that need to distinguish
# "authentic empty plaintext" from "auth failure" should check ciphertext
# length (< 16 bytes is never valid) before calling.
public fn decrypt(ciphertext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    return AesGcm.leo_aes128gcm_decrypt(ciphertext, key, nonce)

# AES-256-GCM: key must be 32 bytes, nonce 12 bytes; otherwise the same
# as encrypt/decrypt above (ciphertext || tag; empty on an authentication
# failure). Used by crypto.sealed.
public fn encrypt256(plaintext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    return AesGcm.leo_aes256gcm_encrypt(plaintext, key, nonce)

public fn decrypt256(ciphertext: Array(Byte), key: Array(Byte), nonce: Array(Byte)) -> Array(Byte)
    return AesGcm.leo_aes256gcm_decrypt(ciphertext, key, nonce)
