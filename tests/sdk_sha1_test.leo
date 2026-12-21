# sdk_sha1_test.leo — crypto.hashing.sha1 correctness against the
# standard FIPS 180-1 test vectors, plus inputs that exercise the
# multi-block/padding path (the empty and "abc" vectors never leave the
# single-block case). Added for RFC 6455's WebSocket handshake
# (Sec-WebSocket-Accept = base64(sha1(key + GUID))).
module tests.sdk_sha1_test

import core.testing
import core.bytes
import core.strings
import crypto.hashing
import crypto.encoding

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(Byte): empty_input = []
    String: h_empty = crypto.encoding.to_hex(crypto.hashing.sha1(empty_input))
    t.assert_eq_string("sha1(empty)", h_empty, "da39a3ee5e6b4b0d3255bfef95601890afd80709")

    String: h_abc = crypto.encoding.to_hex(crypto.hashing.sha1(core.bytes.from_string("abc")))
    t.assert_eq_string("sha1(abc)", h_abc, "a9993e364706816aba3e25717850c26c9cd0d89d")

    # 56-byte input — the other standard single-block vector, exactly 8
    # bytes short of the 56-byte padding boundary.
    String: msg56 = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
    String: h56 = crypto.encoding.to_hex(crypto.hashing.sha1(core.bytes.from_string(msg56)))
    t.assert_eq_string("sha1(56-byte string)", h56, "84983e441c3bd26ebaae4aa1f95129e5e54670f1")

    # 1,000,000 repeated 'a' bytes — the standard multi-block torture
    # vector, well past a single 64-byte block.
    String: a_1m = core.strings.repeat("a", 1000000)
    String: h_1m = crypto.encoding.to_hex(crypto.hashing.sha1(core.bytes.from_string(a_1m)))
    t.assert_eq_string("sha1(1,000,000 x 'a')", h_1m, "34aa973cd4c4daa4f61eeb2bdbad27316534016f")

    # Exactly on a 64-byte block boundary, checked twice for determinism.
    String: a_64 = core.strings.repeat("a", 64)
    String: h_64_a = crypto.encoding.to_hex(crypto.hashing.sha1(core.bytes.from_string(a_64)))
    String: h_64_b = crypto.encoding.to_hex(crypto.hashing.sha1(core.bytes.from_string(a_64)))
    t.assert_eq_string("sha1(64 x 'a') is deterministic", h_64_a, h_64_b)

    Array(Byte): digest = crypto.hashing.sha1(core.bytes.from_string(a_64))
    t.assert_eq_int("digest length is always 20 bytes", digest.len(), 20)

    # RFC 6455 §1.3's own worked handshake example — the exact use case
    # this primitive was added for.
    String: rfc_key = "dGhlIHNhbXBsZSBub25jZQ=="
    String: rfc_guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    String: rfc_accept = crypto.encoding.to_base64(crypto.hashing.sha1(core.bytes.from_string(rfc_key + rfc_guid)))
    t.assert_eq_string("RFC 6455 5.1 worked handshake example", rfc_accept, "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

    t.print_summary("crypto.hashing.sha1")
    return t.failed
