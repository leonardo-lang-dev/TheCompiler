# crypto.signing — Ed25519 signing for Leonardo code, via a thin FFI
# wrapper around OpenSSL (runtime/ed25519_ops.c). Elliptic-curve signing
# is deliberately NOT reimplemented in pure Leonardo the way SHA-256/tar
# were — constant-time big-int/curve arithmetic is a genuine security-
# risk class to hand-roll, unlike a straightforward hash or byte-layout
# format. See runtime/ed25519_ops.c's own header comment for the fuller
# reasoning.
#
# Raw 32/32/64-byte keys/signatures — the same convention as
# compiler/src/signing.rs's package-signing scheme (deliberate symmetry,
# not cosign-compatible; cosign itself conventionally uses ECDSA P-256).
module crypto.signing

import runtime.core.ffi.Ed25519 as Ed25519

public type Ed25519KeyPair(private_key: Array(Byte), public_key: Array(Byte))

# Generates a fresh keypair from OS randomness (OpenSSL's RAND_bytes —
# this seed is the entire security of every signature made with it).
public fn generate_keypair() -> Ed25519KeyPair
    Array(Byte): both = Ed25519.leo_ed25519_keygen()
    Array(Byte): priv_key = both.copy(0, 32)
    Array(Byte): pub_key = both.copy(32, 64)
    return Ed25519KeyPair(priv_key, pub_key)

# Signs msg with the 32-byte raw private key, returning the raw 64-byte
# signature.
public fn sign(msg: Array(Byte), private_key: Array(Byte)) -> Array(Byte)
    return Ed25519.leo_ed25519_sign(msg, private_key)

# Verifies sig (any length — a malformed/truncated signature just fails
# verification rather than raising) against msg under the 32-byte raw
# public key.
public fn verify(msg: Array(Byte), sig: Array(Byte), public_key: Array(Byte)) -> Bool
    return Ed25519.leo_ed25519_verify(msg, sig, public_key)
