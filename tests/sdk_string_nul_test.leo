# sdk_string_nul_test.leo — embedded-NUL String handling.
#
# Leonardo's String runtime representation is a length-header buffer:
# an 8-byte little-endian length immediately before the content bytes,
# followed by a real trailing NUL kept only for cheap .to_cstr()/C
# interop (see runtime/string_ops.c's header comment for the full
# design, and docs/status.md for why this replaced an earlier
# Modified-UTF-8 escape scheme). .len()/concat/substring/==/Array(Byte)
# conversions all read/write that length header directly — none of them
# scan for a terminating byte, so an embedded 0x00 is just an ordinary
# content byte, stored and compared like any other, with NO length
# inflation (unlike the escape scheme this replaced, which encoded NUL
# as a 2-byte sequence). This is deliberately Go's model, not Rust's:
# raw bytes, no UTF-8 well-formedness validation (see docs/status.md
# for the cost/benefit rationale).
#
# This file covers the pure-Leonardo-visible surface: literal length,
# concat, substring, equality, and the Array(Byte) <-> String boundary.
# The FFI .to_cstr() truncation boundary (a real, documented limitation —
# to_cstr() hands back a plain C string, which cannot represent an
# embedded NUL) is covered separately in tests/ffi_native_test.leo, since
# it needs a real extern C call to observe.

module tests.sdk_string_nul_test

import core.testing
import core.bytes

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    # A literal with an embedded NUL must have its real raw byte length --
    # no inflation, no truncation. "a\0b" is exactly 3 bytes ('a', 0x00, 'b').
    String: nul_lit = "a\0b"
    t.assert_eq_int("literal with embedded NUL has raw byte length", nul_lit.len(), 3)

    # NUL-free literals must be completely unaffected (fast-path baseline).
    String: plain = "hello"
    t.assert_eq_int("NUL-free literal length unaffected", plain.len(), 5)

    # substring() around the embedded NUL must see all raw bytes on either
    # side -- byte 0 is 'a', byte 1 is the raw 0x00, byte 2 is 'b'.
    t.assert_eq_string("substring before NUL", nul_lit.substring(0, 1), "a")
    t.assert_eq_string("substring after NUL", nul_lit.substring(2, 3), "b")
    t.assert_eq_int("substring spanning NUL keeps full raw length", nul_lit.substring(0, 3).len(), 3)

    # concat must not stop at the embedded NUL.
    String: concatenated = "a\0b" + "c\0d"
    t.assert_eq_int("concat across embedded NUL keeps both halves", concatenated.len(), 6)

    # == must distinguish a NUL-containing string from its pre-NUL prefix
    # (this is exactly the bug a strlen/strcmp-based implementation would
    # hide: both sides would compare equal at the truncation point).
    t.assert_false("string with embedded NUL != its prefix before the NUL", nul_lit == "a")
    t.assert_true("two identical embedded-NUL strings are still equal", "a\0b" == "a\0b")
    t.assert_false("embedded NUL vs different byte after NUL are not equal", "a\0b" == "a\0c")

    # Array(Byte) <-> String round trip through core.bytes must preserve the
    # genuine 0x00 byte with no encode/decode step at all -- a straight,
    # length-driven memcpy in both directions.
    Array(Byte): raw = core.bytes.from_string(nul_lit)
    t.assert_eq_int("core.bytes.from_string preserves raw 3-byte length", raw.len(), 3)
    t.assert_eq_int("raw byte 0 is 'a'", raw.get(0) as Int, 97)
    t.assert_eq_int("raw byte 1 is a genuine 0x00", raw.get(1) as Int, 0)
    t.assert_eq_int("raw byte 2 is 'b'", raw.get(2) as Int, 98)

    String: round_tripped = core.bytes.to_string(raw)
    t.assert_eq_int("core.bytes.to_string round trip preserves raw length", round_tripped.len(), 3)
    t.assert_true("round trip through Array(Byte) is lossless", round_tripped == nul_lit)

    # NUL-free Array(Byte) <-> String round trip stays byte-identical
    # (fast-path baseline, mirrors the plain-literal check above).
    Array(Byte): plain_raw = core.bytes.from_string(plain)
    t.assert_eq_int("NUL-free from_string length unaffected", plain_raw.len(), 5)
    t.assert_true("NUL-free round trip lossless", core.bytes.to_string(plain_raw) == plain)

    t.print_summary("Embedded-NUL String handling (length-header representation)")
    return t.failed
