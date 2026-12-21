# tests/sdk_deflate_test.leo — core.deflate, a from-scratch RFC 1951
# DEFLATE codec written in pure Leonardo (no zlib/miniz FFI — see the
# module's own header). Two kinds of coverage:
#
#   - self round-trip (deflate() then inflate()) across a spread of
#     input shapes: empty, single byte, short, highly repetitive
#     (exercises LZ77 matches), and a longer varied paragraph
#     (exercises dynamic Huffman with a real, non-degenerate symbol
#     distribution).
#   - cross-checked against core.compress (a zlib FFI wrapper) as an
#     INDEPENDENT oracle in both directions: real zlib-produced raw
#     deflate fed into OUR inflate(), and OUR deflate() output fed into
#     zlib's own decompress — catches a self-consistent-but-wrong
#     encoder/decoder pair that a pure self-round-trip test could
#     never catch on its own. (Real-world interop against the system
#     `zip`/`unzip` binaries and Python's zipfile module is covered
#     separately by runtime/demo_leozip.sh, which needs those external
#     tools installed — this file stays dependency-free so it runs
#     everywhere run_all.sh/valgrind_sweep.sh do.)
module tests.sdk_deflate_test

import core.deflate
import core.compress
import core.bytes
import core.testing

fn self_roundtrip(t: TestReport, label: String, s: String) -> ()
    Array(Byte): data = core.bytes.from_string(s)
    Array(Byte): compressed = core.deflate.deflate(data)
    Result(Array(Byte)): r = core.deflate.inflate(compressed)
    match r
        Ok(out: Array(Byte)) =>
            t.assert_eq_string("self round-trip: " + label, core.bytes.to_string(out), s)
        Err(e: DeflateError) =>
            t.assert_true("self round-trip: " + label + " (inflate error: " + e.message + ")", false)
    return ()

# leo_zlib_compress prepends its own 4-byte big-endian length prefix
# (runtime/zlib_ops.c) in front of the standard 2-byte zlib (RFC 1950)
# header; strip that plus the header (6 bytes) and the 4-byte Adler-32
# trailer to get the raw RFC 1951 stream our inflate() expects.
fn strip_zlib_wrapper(z: Array(Byte)) -> Array(Byte)
    Int: n = z.len()
    return z.copy(6, n - 4)

fn zlib_encodes_our_inflate_decodes(t: TestReport, label: String, s: String) -> ()
    Array(Byte): data = core.bytes.from_string(s)
    Array(Byte): wrapped = core.compress.compress(data)
    Array(Byte): raw = strip_zlib_wrapper(wrapped)
    Result(Array(Byte)): r = core.deflate.inflate(raw)
    match r
        Ok(out: Array(Byte)) =>
            t.assert_eq_string("zlib-encoded, our inflate: " + label, core.bytes.to_string(out), s)
        Err(e: DeflateError) =>
            t.assert_true("zlib-encoded, our inflate: " + label + " (rejected: " + e.message + ")", false)
    return ()

# RFC 1950's own checksum (distinct from core.crc32's CRC-32) — needed
# here only because zlib's `uncompress()` (leo_zlib_decompress's own
# implementation) strictly validates it as part of decoding, so a fake
# all-zero trailer would make this cross-check fail for the wrong
# reason (a bad trailer, not a bad deflate stream). Simple enough
# (two mod-65521 running sums) that it isn't worth a whole SDK module
# just for this one test-support use.
fn adler32(data: Array(Byte)) -> Int
    Int: a = 1
    Int: b = 0
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false =>
                a = (a + (data.get(i) as Int)) % 65521
                b = (b + a) % 65521
                i = i + 1
    return (b << 16) | a

fn our_deflate_zlib_decodes(t: TestReport, label: String, s: String) -> ()
    Array(Byte): data = core.bytes.from_string(s)
    Array(Byte): compressed = core.deflate.deflate(data)
    # Feed our raw deflate stream to zlib by wrapping it in a minimal
    # zlib header (CMF=0x78, FLG=0x01 — a valid, checksum-flag-free
    # combination for level/window defaults) plus the real Adler-32
    # trailer of the ORIGINAL (uncompressed) data, which `uncompress()`
    # validates strictly.
    Array(Byte): wrapped = []
    wrapped.append(120 as Byte)
    wrapped.append(1 as Byte)
    Int: i = 0
    Int: n = compressed.len()
    loop
        match i >= n
            true => break
            false =>
                wrapped.append(compressed.get(i))
                i = i + 1
    Int: adler = adler32(data)
    wrapped.append(((adler >> 24) & 255) as Byte)
    wrapped.append(((adler >> 16) & 255) as Byte)
    wrapped.append(((adler >> 8) & 255) as Byte)
    wrapped.append((adler & 255) as Byte)
    # leo_zlib_decompress's own 4-byte length prefix is BIG-endian
    # (runtime/zlib_ops.c writes the high byte first) — an earlier
    # version of this test got the byte order backwards (little-endian),
    # which doesn't fail cleanly: a short input's length reinterpreted
    # as big-endian becomes a huge bogus `orig_len`, and
    # leo_zlib_decompress allocates + attempts to decompress into a
    # multi-gigabyte buffer, which doesn't crash or error out quickly —
    # it just runs for a very long time, indistinguishable from a hang
    # without actually attaching a debugger to find the spinning
    # thread. Root-caused via a minimal repro before fixing.
    Array(Byte): prefixed = []
    Int: usize = data.len()
    prefixed.append(((usize >> 24) & 255) as Byte)
    prefixed.append(((usize >> 16) & 255) as Byte)
    prefixed.append(((usize >> 8) & 255) as Byte)
    prefixed.append((usize & 255) as Byte)
    Int: j = 0
    Int: m = wrapped.len()
    loop
        match j >= m
            true => break
            false =>
                prefixed.append(wrapped.get(j))
                j = j + 1
    Array(Byte): back = core.compress.decompress(prefixed)
    t.assert_eq_string("our deflate, zlib decodes: " + label, core.bytes.to_string(back), s)
    return ()

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    self_roundtrip(t, "empty", "")
    self_roundtrip(t, "single byte", "x")
    self_roundtrip(t, "short text", "hello world")
    self_roundtrip(t, "repetitive", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

    String: para = "The quick brown fox jumps over the lazy dog. " + "The quick brown fox jumps over the lazy dog. " + "The quick brown fox jumps over the lazy dog. " + "Pack my box with five dozen liquor jugs."
    self_roundtrip(t, "paragraph", para)

    zlib_encodes_our_inflate_decodes(t, "short", "hello world, this is a test of zlib-produced deflate")
    zlib_encodes_our_inflate_decodes(t, "repetitive", "the quick brown fox the quick brown fox the quick brown fox the quick brown fox")

    String: big = ""
    Int: i = 0
    loop
        match i >= 200
            true => break
            false =>
                big = big + "line " + (i as String) + ": the quick brown fox jumps over the lazy dog.\n"
                i = i + 1
    zlib_encodes_our_inflate_decodes(t, "big/varied", big)

    our_deflate_zlib_decodes(t, "short", "hello world, this is a test of our own deflate encoder")
    our_deflate_zlib_decodes(t, "repetitive", "the quick brown fox the quick brown fox the quick brown fox the quick brown fox")
    our_deflate_zlib_decodes(t, "empty", "")
    our_deflate_zlib_decodes(t, "big/varied", big)

    t.print_summary("core.deflate")
    return t.failed
