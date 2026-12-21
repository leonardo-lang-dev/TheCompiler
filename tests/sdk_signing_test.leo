# sdk_signing_test.leo — crypto.signing: Ed25519 keygen/sign/verify
# round-trip + tamper/wrong-key negative cases. Mirrors
# compiler/src/signing.rs's own Rust test suite (same cases, Leonardo
# side) since the two are meant to be interoperable (same raw key/
# signature convention).
module tests.sdk_signing_test

import core.testing
import crypto.signing
import core.bytes
import crypto.encoding

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Ed25519KeyPair: kp = crypto.signing.generate_keypair()
    t.assert_eq_int("private key is 32 bytes", kp.private_key.len(), 32)
    t.assert_eq_int("public key is 32 bytes", kp.public_key.len(), 32)

    Array(Byte): msg = core.bytes.from_string("manifest.json bytes go here")
    Array(Byte): sig = crypto.signing.sign(msg, kp.private_key)
    t.assert_eq_int("signature is 64 bytes", sig.len(), 64)
    t.assert_true("sign then verify round-trips", crypto.signing.verify(msg, sig, kp.public_key))

    Array(Byte): tampered = core.bytes.from_string("tampered manifest bytes here")
    t.assert_true("verify rejects a tampered message", crypto.signing.verify(tampered, sig, kp.public_key) == false)

    Ed25519KeyPair: kp2 = crypto.signing.generate_keypair()
    t.assert_true("verify rejects the wrong public key", crypto.signing.verify(msg, sig, kp2.public_key) == false)

    Array(Byte): short_sig = core.bytes.from_string("too short")
    t.assert_true("verify rejects a malformed (short) signature", crypto.signing.verify(msg, short_sig, kp.public_key) == false)

    Array(Byte): empty_sig = []
    t.assert_true("verify rejects an empty signature", crypto.signing.verify(msg, empty_sig, kp.public_key) == false)

    t.assert_true("two keypairs are never identical (private)", crypto.encoding.to_hex(kp.private_key) != crypto.encoding.to_hex(kp2.private_key))
    t.assert_true("two keypairs are never identical (public)", crypto.encoding.to_hex(kp.public_key) != crypto.encoding.to_hex(kp2.public_key))

    t.print_summary("crypto.signing (Ed25519)")
    return t.failed
