# sdk_sha256_test.leo — crypto.hashing.sha256 correctness against the
# standard FIPS 180-4 test vectors, plus inputs that exercise the
# multi-block/padding path (the empty and "abc" vectors never leave the
# single-block case).
module tests.sdk_sha256_test

import core.testing
import core.bytes
import core.strings
import crypto.hashing
import crypto.encoding

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(Byte): empty_input = []
    String: h_empty = crypto.encoding.to_hex(crypto.hashing.sha256(empty_input))
    t.assert_eq_string("sha256(empty)", h_empty, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

    String: h_abc = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string("abc")))
    t.assert_eq_string("sha256(abc)", h_abc, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    # 56-byte input — the other standard single-block vector, exactly 8
    # bytes short of the 56-byte padding boundary.
    String: msg56 = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
    String: h56 = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string(msg56)))
    t.assert_eq_string("sha256(56-byte string)", h56, "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")

    # 1,000,000 repeated 'a' bytes — the standard multi-block torture
    # vector, well past a single 64-byte block.
    String: a_1m = core.strings.repeat("a", 1000000)
    String: h_1m = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string(a_1m)))
    t.assert_eq_string("sha256(1,000,000 x 'a')", h_1m, "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")

    # Exactly on a 64-byte block boundary, checked twice for determinism.
    String: a_64 = core.strings.repeat("a", 64)
    String: h_64_a = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string(a_64)))
    String: h_64_b = crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string(a_64)))
    t.assert_eq_string("sha256(64 x 'a') is deterministic", h_64_a, h_64_b)

    Array(Byte): digest = crypto.hashing.sha256(core.bytes.from_string(a_64))
    t.assert_eq_int("digest length is always 32 bytes", digest.len(), 32)

    t.print_summary("crypto.hashing.sha256")
    return t.failed
