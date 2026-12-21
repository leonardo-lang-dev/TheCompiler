module tests.sdk_compress_test

import core.compress
import core.bytes
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # ── empty input ──────────────────────────────────────────────────────
    Array(Byte): empty = []
    Array(Byte): empty_c = core.compress.compress(empty)
    Array(Byte): empty_d = core.compress.decompress(empty_c)
    t.assert_eq_int("empty round-trip len", empty_d.len(), 0)

    # ── small, highly-compressible input ────────────────────────────────
    Array(Byte): rep = core.bytes.from_string("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    Array(Byte): rep_c = core.compress.compress(rep)
    Array(Byte): rep_d = core.compress.decompress(rep_c)
    t.assert_eq_int("repeated-byte round-trip len", rep_d.len(), rep.len())
    t.assert_true("repeated-byte round-trip content", core.bytes.to_string(rep_d) == core.bytes.to_string(rep))
    t.assert_true("repeated-byte actually compressed", rep_c.len() < rep.len())

    # ── ordinary text (moderate compressibility) ────────────────────────
    String: msg = "the quick brown fox jumps over the lazy dog, the quick brown fox jumps again"
    Array(Byte): msg_bytes = core.bytes.from_string(msg)
    Array(Byte): msg_c = core.compress.compress(msg_bytes)
    Array(Byte): msg_d = core.compress.decompress(msg_c)
    t.assert_true("text round-trip content", core.bytes.to_string(msg_d) == msg)

    # ── single byte ──────────────────────────────────────────────────────
    Array(Byte): one = core.bytes.from_string("x")
    Array(Byte): one_c = core.compress.compress(one)
    Array(Byte): one_d = core.compress.decompress(one_c)
    t.assert_true("single-byte round-trip", core.bytes.to_string(one_d) == "x")

    t.print_summary("core.compress")
    return t.failed
