# sdk_rsa_test.leo — crypto.rsa: RSA-2048 keygen/sign/verify round-trip +
# tamper/wrong-key negative cases. Mirrors tests/sdk_signing_test.leo's
# own Ed25519 suite (same cases, RS256 side).
module tests.sdk_rsa_test

import core.testing
import crypto.rsa
import core.bytes
import core.strings

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    RsaKeyPair: kp = crypto.rsa.generate_keypair()
    t.assert_true("private key PEM is non-empty", kp.private_key_pem.len() > 0)
    t.assert_true("public key PEM is non-empty", kp.public_key_pem.len() > 0)
    t.assert_true("private key PEM has the PKCS#8 header", core.strings.contains(core.bytes.to_string(kp.private_key_pem), "BEGIN PRIVATE KEY"))
    t.assert_true("public key PEM has the SubjectPublicKeyInfo header", core.strings.contains(core.bytes.to_string(kp.public_key_pem), "BEGIN PUBLIC KEY"))

    Array(Byte): msg = core.bytes.from_string("gcp jwt-bearer signing input goes here")
    Array(Byte): sig = crypto.rsa.sign(msg, kp.private_key_pem)
    t.assert_eq_int("RS256 signature over a 2048-bit key is 256 bytes", sig.len(), 256)
    t.assert_true("sign then verify round-trips", crypto.rsa.verify(msg, sig, kp.public_key_pem))

    Array(Byte): tampered = core.bytes.from_string("tampered signing input goes here")
    t.assert_true("verify rejects a tampered message", crypto.rsa.verify(tampered, sig, kp.public_key_pem) == false)

    RsaKeyPair: kp2 = crypto.rsa.generate_keypair()
    t.assert_true("verify rejects the wrong public key", crypto.rsa.verify(msg, sig, kp2.public_key_pem) == false)

    Array(Byte): short_sig = core.bytes.from_string("too short")
    t.assert_true("verify rejects a malformed (short) signature", crypto.rsa.verify(msg, short_sig, kp.public_key_pem) == false)

    Array(Byte): empty_sig = []
    t.assert_true("verify rejects an empty signature", crypto.rsa.verify(msg, empty_sig, kp.public_key_pem) == false)

    Array(Byte): garbage_pem = core.bytes.from_string("not a real PEM block")
    t.assert_true("verify rejects a malformed public key PEM", crypto.rsa.verify(msg, sig, garbage_pem) == false)
    Array(Byte): sig_with_garbage_key = crypto.rsa.sign(msg, garbage_pem)
    t.assert_eq_int("sign with a malformed private key PEM returns an empty signature", sig_with_garbage_key.len(), 0)

    t.assert_true("two keypairs are never identical (private)", core.bytes.to_string(kp.private_key_pem) != core.bytes.to_string(kp2.private_key_pem))
    t.assert_true("two keypairs are never identical (public)", core.bytes.to_string(kp.public_key_pem) != core.bytes.to_string(kp2.public_key_pem))

    t.print_summary("crypto.rsa (RS256)")
    return t.failed
