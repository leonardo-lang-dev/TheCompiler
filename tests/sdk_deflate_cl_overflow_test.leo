# tests/sdk_deflate_cl_overflow_test.leo — regression test for a real
# bug found by zipping this repository's own ~53 MB of tracked source
# files with core.zip/core.deflate (a stress-test the user explicitly
# asked for): `emit_dynamic_block()`'s existing length-limiting safety
# net only checked the MAIN two alphabets (literal/length, distance)
# against DEFLATE's 15-bit code-length limit. The code-length alphabet
# ITSELF (RFC 1951 §3.2.7 — the 19-symbol alphabet used to RLE-encode
# the other two alphabets' lengths in a dynamic block's header) has its
# own, much TIGHTER limit: its code lengths are transmitted as 3-bit
# fields, so they must fit in 0-7, not 0-15. With only 19 symbols in
# this alphabet, an unbalanced frequency distribution reaches depth 8
# far more easily than the 286-symbol literal/length alphabet ever
# reaches depth 16 (the case the original safety net was written for,
# expected to be astronomically rare) — not remote at all in practice,
# as `tests/fixtures/deflate_cl_alphabet_overflow_fixture.c` (an
# ordinary ~7.8 KB C source file, copied verbatim from
# runtime/vendor/libzip-1.7.3/lib/zip_utf-8.c, one of 926 files zipped
# during the stress test) demonstrates: build_lengths() produced a
# code length of 8 for two symbols in the 19-symbol alphabet, `put_bits`
# silently truncated the written value to its low 3 bits (an unrelated,
# separately-scoped issue — `put_bits` isn't meant to validate its own
# caller's field-width contract, same as every other raw bit-field
# writer in this file), corrupting not just those two fields but an
# extra stray bit spilling into the very next field written — and the
# result failed to decode with "malformed dynamic-huffman block".
#
# Fixed by extending `emit_dynamic_block()`'s existing safety net (see
# the module's own header) with a second check, `max_of(cl_lengths) > 7`,
# right after `cl_lengths` is computed and before any bits are written —
# falls back to STORED blocks exactly like the pre-existing 15-bit
# check does, using the identical, already-tested mechanism.
module tests.sdk_deflate_cl_overflow_test

import core.deflate
import core.bytes
import core.testing
import os.fs

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Result(File): fo = os.fs.open_read("tests/fixtures/deflate_cl_alphabet_overflow_fixture.c")
    match fo
        Err(e: IOError) =>
            t.assert_true("fixture file opens: " + e.message, false)
        Ok(f: File) =>
            Array(Byte): data = f.read_all()
            f.close()
            t.assert_true("fixture is non-empty", data.len() > 0)

            Array(Byte): compressed = core.deflate.deflate(data)
            Result(Array(Byte)): r = core.deflate.inflate(compressed)
            match r
                Ok(out: Array(Byte)) =>
                    t.assert_eq_string("cl-alphabet-overflow fixture round-trips", core.bytes.to_string(out), core.bytes.to_string(data))
                Err(e2: DeflateError) =>
                    t.assert_true("inflate succeeds: " + e2.message, false)

    t.print_summary("core.deflate: code-length-alphabet 3-bit overflow (regression)")
    return t.failed
