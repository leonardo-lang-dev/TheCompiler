# tests/sdk_zip_test.leo — core.zip, a ZIP archive reader/writer
# written in pure Leonardo on top of core.deflate + core.crc32 (no
# zlib/miniz/C compression library anywhere in the chain — see
# core.zip's own header). Covers create_archive()/read_archive()
# round-tripping multiple entries (including an empty entry, a highly
# compressible one, and a "/"-nested path), plus read_archive()'s
# error paths on malformed input. Real-world interop against the
# system `zip`/`unzip` binaries and Python's zipfile module — proving
# this reads/writes archives any other tool can too, not just its own
# — is covered separately by runtime/demo_leozip.sh (needs those
# external tools installed); this file stays dependency-free so it
# runs everywhere run_all.sh/valgrind_sweep.sh do.
module tests.sdk_zip_test

import core.zip
import core.bytes
import core.testing

sync fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])

    Array(ZipEntry): entries = []
    entries.append(ZipEntry("hello.txt", core.bytes.from_string("Hello, Leonardo!\n")))
    entries.append(ZipEntry("repeat.txt", core.bytes.from_string("abcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabcabc")))
    entries.append(ZipEntry("empty.txt", core.bytes.from_string("")))
    entries.append(ZipEntry("dir/nested.txt", core.bytes.from_string("nested file content, exercising a '/' path in the name")))

    Array(Byte): archive = core.zip.create_archive(entries)
    t.assert_true("archive is non-empty", archive.len() > 0)

    Result(Array(ZipEntry)): rr = core.zip.read_archive(archive)
    match rr
        Ok(back: Array(ZipEntry)) =>
            t.assert_eq_int("round-trip entry count", back.len(), entries.len())
            Int: i = 0
            loop
                match i >= entries.len()
                    true => break
                    false =>
                        ZipEntry: want = entries.get(i)
                        ZipEntry: got = back.get(i)
                        t.assert_eq_string("entry name at " + (i as String), got.name, want.name)
                        t.assert_eq_string("entry content: " + want.name, core.bytes.to_string(got.data), core.bytes.to_string(want.data))
                        i = i + 1
        Err(e: ZipReadError) =>
            t.assert_true("read_archive succeeds: " + e.message, false)

    # A single-entry archive whose content is large and repetitive
    # enough to genuinely exercise DEFLATE (not just STORE) — checks
    # the archive actually shrinks, not just that it round-trips.
    String: big = ""
    Int: j = 0
    loop
        match j >= 100
            true => break
            false =>
                big = big + "the quick brown fox jumps over the lazy dog. "
                j = j + 1
    Array(ZipEntry): big_entries = []
    big_entries.append(ZipEntry("big.txt", core.bytes.from_string(big)))
    Array(Byte): big_archive = core.zip.create_archive(big_entries)
    t.assert_true("compressible entry shrinks the archive well below its own size", big_archive.len() < core.bytes.from_string(big).len() / 2)

    Result(Array(ZipEntry)): rr2 = core.zip.read_archive(big_archive)
    match rr2
        Ok(back2: Array(ZipEntry)) =>
            t.assert_eq_string("big entry round-trips", core.bytes.to_string(back2.get(0).data), big)
        Err(e2: ZipReadError) =>
            t.assert_true("big archive read_archive succeeds: " + e2.message, false)

    # An entry whose content doesn't compress (already-random-looking
    # bytes here approximated by non-repeating text) still round-trips
    # correctly via the store-fallback (compressed size >= original ->
    # STORE instead of DEFLATE — core.zip.create_archive's own choice).
    Array(ZipEntry): tiny_entries = []
    tiny_entries.append(ZipEntry("t.txt", core.bytes.from_string("x")))
    Array(Byte): tiny_archive = core.zip.create_archive(tiny_entries)
    Result(Array(ZipEntry)): rr3 = core.zip.read_archive(tiny_archive)
    match rr3
        Ok(back3: Array(ZipEntry)) =>
            t.assert_eq_string("tiny (store-fallback) entry round-trips", core.bytes.to_string(back3.get(0).data), "x")
        Err(e3: ZipReadError) =>
            t.assert_true("tiny archive read_archive succeeds: " + e3.message, false)

    # ── Error paths ──────────────────────────────────────────────────
    Result(Array(ZipEntry)): bad1 = core.zip.read_archive(core.bytes.from_string("not a zip file at all"))
    match bad1
        Err(e4: ZipReadError) =>
            t.assert_true("garbage input is rejected", true)
        Ok(x: Array(ZipEntry)) =>
            t.assert_true("garbage input should have been rejected", false)

    Result(Array(ZipEntry)): bad2 = core.zip.read_archive([])
    match bad2
        Err(e5: ZipReadError) =>
            t.assert_true("empty input is rejected", true)
        Ok(y: Array(ZipEntry)) =>
            t.assert_true("empty input should have been rejected", false)

    # An empty-entries archive (just an EOCD record, 0 files) is itself
    # a well-formed, if degenerate, ZIP archive.
    Array(ZipEntry): no_entries = []
    Array(Byte): empty_archive = core.zip.create_archive(no_entries)
    Result(Array(ZipEntry)): rr4 = core.zip.read_archive(empty_archive)
    match rr4
        Ok(back4: Array(ZipEntry)) =>
            t.assert_eq_int("zero-entry archive round-trips as zero entries", back4.len(), 0)
        Err(e6: ZipReadError) =>
            t.assert_true("zero-entry archive reads back: " + e6.message, false)

    t.print_summary("core.zip")
    return t.failed
