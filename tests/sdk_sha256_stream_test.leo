# sdk_sha256_stream_test.leo — crypto.hashing.Sha256, the incremental
# SHA-256: the FIPS 180-4 vectors fed in pieces, and the property it exists
# for — any split of the input gives the digest the one-shot `sha256` gives
# for the whole (which sdk_sha256_test.leo checks against the vectors).
module tests.sdk_sha256_stream_test

import core.testing
import core.bytes
import core.strings
import crypto.hashing
import crypto.encoding

# `data` fed in pieces of `piece` bytes.
fn streamed(data: Array(Byte), piece: Int) -> String
    Sha256: s = crypto.hashing.sha256_start()
    Int: at = 0
    loop
        match at >= data.len()
            true => break
            false => ()
        Array(Byte): chunk = []
        Int: end = at + piece
        match end > data.len()
            true =>
                end = data.len()
            false => ()
        Int: i = at
        loop
            match i >= end
                true => break
                false =>
                    chunk.append(data.get(i))
                    i = i + 1
        s.update(chunk)
        at = end
    return crypto.encoding.to_hex(s.finish())

# n bytes with a pattern that changes along the way.
fn pattern(n: Int) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                out.append(((i * 7 + i / 13) & 255) as Byte)
                i = i + 1
    return out

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # Nothing fed: the empty digest.
    Sha256: none = crypto.hashing.sha256_start()
    t.assert_eq_string("no update gives sha256(empty)", crypto.encoding.to_hex(none.finish()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

    # The FIPS vectors, in one piece and a byte at a time.
    Array(Byte): abc = core.bytes.from_string("abc")
    t.assert_eq_string("abc in one piece", streamed(abc, 3), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    t.assert_eq_string("abc a byte at a time", streamed(abc, 1), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    Array(Byte): m56 = core.bytes.from_string("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
    t.assert_eq_string("the 56-byte vector in pieces of 5", streamed(m56, 5), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    Array(Byte): m1m = core.bytes.from_string(core.strings.repeat("a", 1000000))
    t.assert_eq_string("1,000,000 x 'a' in pieces of 4096", streamed(m1m, 4096), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")

    # Every length across the padding boundaries (55, 56, 63, 64, 65, 119,
    # 120) against the one-shot, in pieces that never line up with blocks.
    Int: n = 0
    Int: mismatches = 0
    loop
        match n > 130
            true => break
            false => ()
        Array(Byte): data = pattern(n)
        String: want = crypto.encoding.to_hex(crypto.hashing.sha256(data))
        match streamed(data, 1) == want
            true => ()
            false =>
                mismatches = mismatches + 1
        match streamed(data, 7) == want
            true => ()
            false =>
                mismatches = mismatches + 1
        match streamed(data, 64) == want
            true => ()
            false =>
                mismatches = mismatches + 1
        match streamed(data, 65) == want
            true => ()
            false =>
                mismatches = mismatches + 1
        n = n + 1
    t.assert_eq_int("lengths 0..130 in pieces of 1, 7, 64 and 65 match the one-shot", mismatches, 0)

    # finish() leaves the hash usable: more input after it continues.
    Sha256: s = crypto.hashing.sha256_start()
    s.update(core.bytes.from_string("ab"))
    String: first = crypto.encoding.to_hex(s.finish())
    s.update(core.bytes.from_string("c"))
    t.assert_eq_string("finish() does not consume the hash", crypto.encoding.to_hex(s.finish()), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    t.assert_eq_string("finish() of a prefix is that prefix's digest", first, crypto.encoding.to_hex(crypto.hashing.sha256(core.bytes.from_string("ab"))))

    t.print_summary("crypto.hashing.Sha256")
    return t.failed
