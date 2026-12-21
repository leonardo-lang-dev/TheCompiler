# sdk_pbkdf2_test.leo — crypto.pbkdf2.pbkdf2_hmac_sha256 correctness,
# cross-validated against Python's hashlib.pbkdf2_hmac('sha256', ...)
# (not scram.leo's own code) for every vector below — same discipline as
# crypto.hkdf's own test. v4 exercises the multi-block path (dkLen=40 >
# HASH_LEN=32, so derive_block runs twice); v6 calls pbkdf2_hmac_sha256
# twice with the SAME shared password/salt variables to catch the
# array-concat-mutates-receiver bug class this module's own comments
# document avoiding.
module tests.sdk_pbkdf2_test

import core.testing
import core.bytes
import crypto.encoding
import crypto.pbkdf2

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(Byte): v1 = crypto.pbkdf2.pbkdf2_hmac_sha256(core.bytes.from_string("password"), core.bytes.from_string("salt"), 1, 32)
    t.assert_eq_string("PBKDF2 c=1", crypto.encoding.to_hex(v1),
        "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")

    Array(Byte): v2 = crypto.pbkdf2.pbkdf2_hmac_sha256(core.bytes.from_string("password"), core.bytes.from_string("salt"), 2, 32)
    t.assert_eq_string("PBKDF2 c=2", crypto.encoding.to_hex(v2),
        "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43")

    Array(Byte): v3 = crypto.pbkdf2.pbkdf2_hmac_sha256(core.bytes.from_string("password"), core.bytes.from_string("salt"), 4096, 32)
    t.assert_eq_string("PBKDF2 c=4096", crypto.encoding.to_hex(v3),
        "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")

    Array(Byte): v4 = crypto.pbkdf2.pbkdf2_hmac_sha256(
        core.bytes.from_string("passwordPASSWORDpassword"),
        core.bytes.from_string("saltSALTsaltSALTsaltSALTsaltSALTsalt"),
        4096, 40)
    t.assert_eq_int("PBKDF2 multi-block dkLen", v4.len(), 40)
    t.assert_eq_string("PBKDF2 multi-block (dkLen=40 > HASH_LEN=32)", crypto.encoding.to_hex(v4),
        "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1c635518c7dac47e9")

    Array(Byte): v5 = crypto.pbkdf2.pbkdf2_hmac_sha256(core.bytes.from_string(""), core.bytes.from_string("salt"), 1, 32)
    t.assert_eq_string("PBKDF2 empty password", crypto.encoding.to_hex(v5),
        "f135c27993baf98773c5cdb40a5706ce6a345cde61b000a67858650cd6a324d7")

    # Repeated-call regression check: same shared password/salt variables
    # used across two separate calls must not mutate each other.
    Array(Byte): shared_password = core.bytes.from_string("sharedpw")
    Array(Byte): shared_salt = core.bytes.from_string("sharedsalt")
    Array(Byte): v6a = crypto.pbkdf2.pbkdf2_hmac_sha256(shared_password, shared_salt, 1000, 32)
    Array(Byte): v6b = crypto.pbkdf2.pbkdf2_hmac_sha256(shared_password, shared_salt, 1000, 32)
    t.assert_eq_string("PBKDF2 repeated call 1", crypto.encoding.to_hex(v6a),
        "105320bc03cee7baa3a8d08f851f18e443d899968072ae562e26c0a617118a18")
    t.assert_eq_string("PBKDF2 repeated call 2 (shared password/salt untouched)", crypto.encoding.to_hex(v6b),
        "105320bc03cee7baa3a8d08f851f18e443d899968072ae562e26c0a617118a18")

    t.print_summary("crypto.pbkdf2 (RFC 8018 PBKDF2-HMAC-SHA256)")
    return t.failed
