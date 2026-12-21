# examples/leozip — a real zip/unzip utility, written entirely in
# Leonardo: the DEFLATE codec (core.deflate), the CRC-32 checksum
# (core.crc32), and the ZIP container format itself (core.zip) are all
# pure Leonardo, with no zlib/miniz/C compression library anywhere in
# the chain. This program is the end-to-end proof: it builds a real
# .zip archive from examples/leozip/testdata/ using only those modules,
# reads it back and verifies every byte, and — when run via
# runtime/demo_leozip.sh — also reads a reference archive built by the
# REAL system `zip` binary, proving interop with an independent,
# battle-tested encoder (and the demo script separately hands OUR
# archive to the real `unzip` and Python's zipfile module, proving
# interop the other direction too).
#
# Leonardo programs have no argv/env access (`fn run()` takes no
# parameters — see docs/leonardo-spec.md), so every path below is
# fixed rather than passed on a command line, exactly like every other
# example in this tree (examples/kv_store, examples/job_queue, ...).
# runtime/demo_leozip.sh populates OUT_DIR/reference.zip before
# invoking this program and independently checks OUT_DIR/leozip_demo.zip
# afterward — run this file directly (`leonardo-c run
# examples/leozip/main.leo`) and phase 3 below just skips itself if
# that reference file isn't there yet.
module examples.leozip.main

import core.zip
import core.bytes
import core.testing
import os.fs
import io.console

const String: SRC_DIR = "examples/leozip/testdata"
const String: OUT_DIR = "/tmp/leozip_demo"

fn read_whole_file(path: String) -> Array(Byte)
    Result(File): fo = os.fs.open_read(path)
    match fo
        Ok(f: File) =>
            Array(Byte): data = f.read_all()
            f.close()
            return data
        Err(e: IOError) =>
            return []

fn write_whole_file(path: String, data: Array(Byte)) -> Bool
    Result(File): fo = os.fs.open_write(path)
    match fo
        Ok(f: File) =>
            f.write_bytes(data)
            f.close()
            return true
        Err(e: IOError) =>
            return false

# Every file under `dir`, recursively, as ZipEntry(archive-relative
# "/"-joined name, raw bytes) — mirrors sdk/tools/pkgmgr/cli.leo's own
# list_leo_files_recursive (the established pattern for this exact
# list_dir + is_dir recursive-walk shape in this codebase).
fn collect_files(dir: String, rel: String) -> Array(ZipEntry)
    Array(ZipEntry): out = []
    Array(String): entries = os.fs.list_dir(dir)
    Int: i = 0
    Int: n = entries.len()
    loop
        match i >= n
            true => break
            false =>
                String: name = entries.get(i)
                String: full = dir + "/" + name
                String: arc_name = when
                    rel == "" => name
                    _ => rel + "/" + name
                match os.fs.is_dir(full)
                    true =>
                        out = out.concat(collect_files(full, arc_name))
                    false =>
                        out.append(ZipEntry(arc_name, read_whole_file(full)))
                i = i + 1
    return out

fn find_entry(entries: Array(ZipEntry), name: String) -> Option(ZipEntry)
    Int: i = 0
    Int: n = entries.len()
    loop
        match i >= n
            true => break
            false =>
                match entries.get(i).name == name
                    true => return Some(entries.get(i))
                    false => ()
                i = i + 1
    return None

fn verify_against_source(t: TestReport, label: String, source_entries: Array(ZipEntry), got_entries: Array(ZipEntry)) -> ()
    Int: i = 0
    Int: n = source_entries.len()
    loop
        match i >= n
            true => break
            false =>
                ZipEntry: want = source_entries.get(i)
                Option(ZipEntry): got_opt = find_entry(got_entries, want.name)
                match got_opt
                    Some(got: ZipEntry) =>
                        t.assert_eq_string(label + ": " + want.name, core.bytes.to_string(got.data), core.bytes.to_string(want.data))
                    None =>
                        t.assert_true(label + ": has entry " + want.name, false)
                i = i + 1
    return ()

public fn run() -> Int
    TestReport: t = TestReport(passed: 0, failed: 0, failures: [])
    os.fs.mkdir(OUT_DIR)

    # ── Phase 1: build a real .zip archive from testdata/, using only
    # core.zip/core.deflate/core.crc32 (pure Leonardo, no C compression).
    Array(ZipEntry): source_entries = collect_files(SRC_DIR, "")
    t.assert_true("collected at least one source file", source_entries.len() > 0)
    Array(Byte): archive = core.zip.create_archive(source_entries)
    write_whole_file(OUT_DIR + "/leozip_demo.zip", archive)
    io.console.println("built " + OUT_DIR + "/leozip_demo.zip (" + (archive.len() as String) + " bytes, " + (source_entries.len() as String) + " entries)")

    # ── Phase 2: read our own archive back with our own reader —
    # verifies create_archive() and read_archive() agree with each other.
    Result(Array(ZipEntry)): rr = core.zip.read_archive(archive)
    match rr
        Ok(back: Array(ZipEntry)) =>
            t.assert_eq_int("self round-trip entry count", back.len(), source_entries.len())
            verify_against_source(t, "self round-trip", source_entries, back)
        Err(e: ZipReadError) =>
            t.assert_true("read_archive succeeds: " + e.message, false)

    # ── Phase 3: read a REFERENCE archive built by the real system
    # `zip` tool (populated by runtime/demo_leozip.sh before this
    # program runs) — proves OUR reader correctly decodes a real-world
    # DEFLATE stream from an independent encoder, not just our own.
    String: ref_path = OUT_DIR + "/reference.zip"
    match os.fs.exists(ref_path)
        true =>
            Array(Byte): ref_archive = read_whole_file(ref_path)
            Result(Array(ZipEntry)): rr2 = core.zip.read_archive(ref_archive)
            match rr2
                Ok(ref_entries: Array(ZipEntry)) =>
                    verify_against_source(t, "system-`zip`-built archive", source_entries, ref_entries)
                Err(e2: ZipReadError) =>
                    t.assert_true("reference zip read_archive succeeds: " + e2.message, false)
        false =>
            io.console.println("(no reference.zip at " + ref_path + " yet — run via runtime/demo_leozip.sh for the full system-`zip` interop check)")

    t.print_summary("leozip: pure-Leonardo DEFLATE + ZIP, self round-trip + real-tool interop")
    return t.failed
