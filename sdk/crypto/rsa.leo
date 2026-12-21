# crypto.rsa — RSA-2048 keypair generation and RSASSA-PKCS1-v1_5/SHA-256
# (RS256) signing/verification for Leonardo, via a thin FFI wrapper
# around OpenSSL (runtime/rsa_ops.c). Same rationale as crypto.signing's
# Ed25519/crypto.ec_p256's ECDSA-P256: constant-time big-int arithmetic
# is a genuine security-risk class to hand-roll, so it stays a wrapper
# around an audited native implementation rather than a pure-Leonardo
# reimplementation — see runtime/rsa_ops.c's own header comment for the
# fuller reasoning.
#
# Built to close the one real, previously-documented gap in
# gcp.firestore.auth/gcp.secretmanager.auth: the service-account-JSON-key
# JWT-bearer OAuth2 flow, which needs RS256 signing and had no RSA
# primitive anywhere in this SDK until now.
#
# Key encoding: PEM (not raw bytes, unlike crypto.ec_p256's fixed-width
# convention) — private keys are PKCS#8 ("-----BEGIN PRIVATE KEY-----"),
# public keys are SubjectPublicKeyInfo ("-----BEGIN PUBLIC KEY-----").
# Deliberate: a Google Cloud service-account JSON key's own "private_key"
# field IS a PKCS#8 PEM block verbatim, so carrying PEM straight through
# means zero ASN.1/DER work anywhere in this SDK, on either side of the
# FFI boundary — see rsa_ops.c's own header comment for the fuller
# reasoning. Fixed at 2048 bits, the size Google Cloud actually issues.
module crypto.rsa

import runtime.core.ffi.Rsa as Rsa

public type RsaKeyPair(private_key_pem: Array(Byte), public_key_pem: Array(Byte))

# Generates a fresh 2048-bit RSA keypair, both halves PEM-encoded.
public fn generate_keypair() -> RsaKeyPair
    Array(Byte): priv_pem = Rsa.leo_rsa_generate_private_key_pem()
    Array(Byte): pub_pem = Rsa.leo_rsa_public_key_from_private_pem(priv_pem)
    return RsaKeyPair(priv_pem, pub_pem)

# RS256 sign: msg with a PKCS#8 PEM private key, returning the raw
# signature bytes (256 bytes for a 2048-bit key). An empty array signals
# a malformed private_key_pem — callers that need to distinguish "empty
# signature" from "signing succeeded" should check private_key_pem
# themselves first; there is no legitimate zero-byte RS256 signature.
public fn sign(msg: Array(Byte), private_key_pem: Array(Byte)) -> Array(Byte)
    return Rsa.leo_rsa_sign_rs256(msg, private_key_pem)

# Verifies an RS256 signature against msg under a SubjectPublicKeyInfo
# PEM public key. A malformed signature/key just fails verification
# rather than raising.
public fn verify(msg: Array(Byte), sig: Array(Byte), public_key_pem: Array(Byte)) -> Bool
    return Rsa.leo_rsa_verify_rs256(msg, sig, public_key_pem)
