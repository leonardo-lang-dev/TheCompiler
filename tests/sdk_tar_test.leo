# sdk_tar_test.leo — core.tar's USTAR writer: byte-level structural
# checks runnable purely in-process (magic/version/typeflag/checksum,
# multi-entry sequencing, 512-byte padding, end-of-archive marker). The
# companion shell check (tests/tar_extract_check.sh) additionally proves
# the output extracts correctly with the system `tar` binary — a
# read-only sanity check of the *output format*, not a dependency of the
# runtime path.
module tests.sdk_tar_test

import core.testing
import core.tar
import core.bytes

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(TarEntry): entries = []
    entries.append(TarEntry("hello.txt", 420, 5, core.bytes.from_string("hello")))
    entries.append(TarEntry("empty.txt", 420, 0, core.bytes.from_string("")))
    Array(Byte): archive = core.tar.write(entries)

    # 2 entries * (1 header block + >=1 data block) + 2 zero end blocks,
    # every block 512 bytes -> total length must be a multiple of 512.
    t.assert_eq_int("archive length is a multiple of 512", archive.len() % 512, 0)

    # Entry 1 header: name at offset 0.
    Array(Byte): name1 = archive.copy(0, 9)
    t.assert_eq_string("entry 1 name", core.bytes.to_string(name1), "hello.txt")

    # magic "ustar\0" at offset 257, version "00" at offset 263.
    Array(Byte): magic1 = archive.copy(257, 262)
    t.assert_eq_string("entry 1 magic", core.bytes.to_string(magic1), "ustar")
    t.assert_eq_int("entry 1 magic null terminator", archive.get(262) as Int, 0)
    t.assert_eq_int("entry 1 version byte 0", archive.get(263) as Int, 48)
    t.assert_eq_int("entry 1 version byte 1", archive.get(264) as Int, 48)

    # typeflag '0' (regular file) at offset 156.
    t.assert_eq_int("entry 1 typeflag", archive.get(156) as Int, 48)

    # size field at offset 124..136: octal "5" right-padded... left-padded
    # with zeros, i.e. "00000000005\0".
    Array(Byte): size1 = archive.copy(124, 135)
    t.assert_eq_string("entry 1 size field digits", core.bytes.to_string(size1), "00000000005")
    t.assert_eq_int("entry 1 size field terminator", archive.get(135) as Int, 0)

    # Header checksum: recompute independently (sum of all 512 header
    # bytes with the chksum field replaced by 8 spaces) and confirm it
    # matches what write() embedded, parsed back out of the octal field.
    Int: recomputed = 0
    Int: i = 0
    loop
        match i >= 512
            true => break
            false =>
                match i >= 148 and i < 156
                    true  =>
                        recomputed = recomputed + 32
                    false =>
                        recomputed = recomputed + (archive.get(i) as Int)
                i = i + 1
    Array(Byte): chk_digits = archive.copy(148, 154)
    String: chk_str = core.bytes.to_string(chk_digits)
    Int: embedded_checksum = 0
    Int: k = 0
    loop
        match k >= chk_str.len()
            true => break
            false =>
                embedded_checksum = (embedded_checksum * 8) + (chk_str.byte_at(k) - 48)
                k = k + 1
    t.assert_eq_int("entry 1 header checksum is internally consistent", embedded_checksum, recomputed)
    t.assert_eq_int("entry 1 checksum field byte 6 is NUL", archive.get(154) as Int, 0)
    t.assert_eq_int("entry 1 checksum field byte 7 is space", archive.get(155) as Int, 32)

    # Entry 1's data ("hello", 5 bytes) starts right after its 512-byte
    # header, padded to the next 512-byte boundary -> entry 2's header
    # starts at offset 512 + 512 = 1024.
    Array(Byte): hello_bytes = archive.copy(512, 517)
    t.assert_eq_string("entry 1 data bytes", core.bytes.to_string(hello_bytes), "hello")
    Array(Byte): name2 = archive.copy(1024, 1033)
    t.assert_eq_string("entry 2 name", core.bytes.to_string(name2), "empty.txt")

    # Entry 2 has 0 bytes of data (no data block at all — 0 pads to 0,
    # not up to a full 512-byte block), so the end-of-archive marker (two
    # 512-byte zero blocks) starts right after entry 2's own header, at
    # 1024 + 512 = 1536, and the whole archive is exactly 1536 + 1024.
    t.assert_eq_int("total archive length", archive.len(), 1536 + 1024)
    Int: tail_start = 1536
    Bool: tail_all_zero = true
    Int: j = tail_start
    loop
        match j >= archive.len()
            true => break
            false =>
                match (archive.get(j) as Int) != 0
                    true  =>
                        tail_all_zero = false
                    false => ()
                j = j + 1
    t.assert_true("end-of-archive marker is all zero bytes", tail_all_zero)

    t.print_summary("core.tar (USTAR writer)")
    return t.failed
