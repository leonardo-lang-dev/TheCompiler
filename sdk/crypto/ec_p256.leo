# crypto.ec_p256 — EC P-256 (secp256r1) key generation, ECDH, and
# ES256 (ECDSA-P256/SHA-256) signing/verification, via a thin FFI
# wrapper around OpenSSL (runtime/ec_p256_ops.c). Same rationale as
# crypto.signing's Ed25519: elliptic-curve arithmetic stays a wrapper
# around an audited native implementation rather than a pure-Leonardo
# reimplementation — see runtime/ec_p256_ops.c's own header comment.
#
# Built for net.webpush: ECDH is RFC 8291's message-encryption key
# agreement; sign/verify is RFC 8292 VAPID's JWT authentication.
#
# Key/signature encoding (raw, not DER/PEM — see ec_p256_ops.c for the
# exact byte layout each one is):
#   private_key: 32 bytes
#   public_key: 65 bytes, SEC1 uncompressed point (0x04 || X || Y) —
#     exactly the wire format Web Push subscriptions' `p256dh` field and
#     VAPID's `k=` Authorization parameter already use, so no reshaping
#     is needed between this module and net.webpush's own base64url
#     encode/decode of those fields.
#   signature: 64 bytes, raw r || s (JWS ES256 format — NOT the DER
#     SEQUENCE a generic ECDSA library would produce; ec_p256_ops.c
#     handles that conversion so nothing above this layer has to).
module crypto.ec_p256

import runtime.core.ffi.EcP256 as EcP256

public type EcP256KeyPair(private_key: Array(Byte), public_key: Array(Byte))

# Generates a fresh keypair from OS randomness (OpenSSL's RAND_bytes).
public fn generate_keypair() -> EcP256KeyPair
    Array(Byte): both = EcP256.leo_ec_p256_keygen()
    Array(Byte): priv_key = both.copy(0, 32)
    Array(Byte): pub_key = both.copy(32, 97)
    return EcP256KeyPair(priv_key, pub_key)

# Raw ECDH: the X coordinate of private_key * peer_public_key, 32 bytes
# — the shared secret RFC 8291's HKDF chain (crypto.hkdf) starts from.
# Returns an empty Array(Byte) (never raises) if peer_public_key isn't a
# valid point on the curve — net.webpush's caller hands this a
# subscription's externally-supplied p256dh key, so a malformed peer
# key is an expected failure mode to check for (empty .len()), not an
# internal invariant.
public fn ecdh(private_key: Array(Byte), peer_public_key: Array(Byte)) -> Array(Byte)
    return EcP256.leo_ec_p256_ecdh(private_key, peer_public_key)

# ES256 sign: msg with the 32-byte raw private key, returning the raw
# 64-byte r||s signature RFC 8292's VAPID JWT puts in its third segment.
public fn sign(msg: Array(Byte), private_key: Array(Byte)) -> Array(Byte)
    return EcP256.leo_ec_p256_sign(msg, private_key)

# Verifies a raw 64-byte r||s sig against msg under the 65-byte
# uncompressed public key. A malformed signature/key just fails
# verification rather than raising.
public fn verify(msg: Array(Byte), sig: Array(Byte), public_key: Array(Byte)) -> Bool
    return EcP256.leo_ec_p256_verify(msg, sig, public_key)
