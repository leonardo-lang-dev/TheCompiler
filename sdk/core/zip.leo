# core.zip — ZIP archive reader/writer (PKZIP APPNOTE local/central
# headers + end-of-central-directory record), written in pure Leonardo
# on top of core.deflate (also pure Leonardo — no zlib/miniz FFI
# anywhere in the chain) and core.crc32.
#
# Scope: standard 32-bit ZIP (no ZIP64 — entries and archives stay well
# under the 4 GiB / 65535-entry limits that would require it), no
# encryption, no split archives, no per-entry comments, one flat name
# per entry (a caller wanting directory structure just uses "/"-
# separated names, same as every other zip tool). Compression method is
# chosen per entry: DEFLATE (method 8) via core.deflate, falling back
# to STORE (method 0) whenever deflate wouldn't actually shrink the
# entry (incompressible or tiny data) — always correct, never worse
# than storing.
#
# create_archive()'s output is readable by any standard zip tool
# (`unzip`, Python's zipfile, Info-ZIP) since it's ordinary DEFLATE/
# STORE inside ordinary PKZIP framing; read_archive() likewise reads
# archives built by any of those tools, not just this module's own
# output — see tests/zip_roundtrip_test.leo and examples/leozip's own
# demo script for interop validation against the system `zip`/`unzip`
# binaries and Python's zipfile module.
module core.zip

import core.deflate
import core.crc32
import core.bytes

public type ZipEntry(name: String, data: Array(Byte))
public type ZipReadError(message: String)

const Int: LOCAL_HEADER_SIG = 67324752
const Int: CENTRAL_HEADER_SIG = 33639248
const Int: EOCD_SIG = 101010256

# Fixed MS-DOS date/time (1980-01-01 00:00:00, the MS-DOS epoch) for
# every entry — a deterministic/reproducible archive needs no clock
# API at all, and no reader treats this date as invalid (it's the
# oldest representable one, used by every "reproducible build" zip
# tool for exactly this reason).
const Int: DOS_TIME = 0
const Int: DOS_DATE = 33

# ── Little-endian read/write over a plain byte buffer ────────────────

fn read_u16(buf: Array(Byte), off: Int) -> Int
    Int: b0 = buf.get(off) as Int
    Int: b1 = buf.get(off + 1) as Int
    return b0 | (b1 << 8)

fn read_u32(buf: Array(Byte), off: Int) -> Int
    Int: b0 = buf.get(off) as Int
    Int: b1 = buf.get(off + 1) as Int
    Int: b2 = buf.get(off + 2) as Int
    Int: b3 = buf.get(off + 3) as Int
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)

sync fn write_u16(buf: Array(Byte), v: Int) -> ()
    buf.append((v & 255) as Byte)
    buf.append(((v >> 8) & 255) as Byte)
    return ()

sync fn write_u32(buf: Array(Byte), v: Int) -> ()
    buf.append((v & 255) as Byte)
    buf.append(((v >> 8) & 255) as Byte)
    buf.append(((v >> 16) & 255) as Byte)
    buf.append(((v >> 24) & 255) as Byte)
    return ()

sync fn write_bytes(buf: Array(Byte), data: Array(Byte)) -> ()
    Int: i = 0
    Int: n = data.len()
    loop
        match i >= n
            true => break
            false =>
                buf.append(data.get(i))
                i = i + 1
    return ()

fn filled_ints(n: Int, v: Int) -> Array(Int)
    Array(Int): a = []
    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                a.append(v)
                i = i + 1
    return a

# ── Write ─────────────────────────────────────────────────────────────

public fn create_archive(entries: Array(ZipEntry)) -> Array(Byte)
    Array(Byte): out = []
    Int: n = entries.len()
    Array(Int): offsets = filled_ints(n, 0)
    Array(Int): methods = filled_ints(n, 0)
    Array(Int): crcs = filled_ints(n, 0)
    Array(Int): csizes = filled_ints(n, 0)
    Array(Int): usizes = filled_ints(n, 0)

    Int: i = 0
    loop
        match i >= n
            true => break
            false =>
                ZipEntry: e = entries.get(i)
                offsets.set(i, out.len())
                Int: crc = core.crc32.crc32(e.data)
                Array(Byte): compressed = core.deflate.deflate(e.data)
                Int: method = 8
                Array(Byte): payload = compressed
                match compressed.len() >= e.data.len()
                    true =>
                        method = 0
                        payload = e.data
                    false => ()
                Array(Byte): name_bytes = core.bytes.from_string(e.name)
                write_u32(out, LOCAL_HEADER_SIG)
                write_u16(out, 20)
                write_u16(out, 0)
                write_u16(out, method)
                write_u16(out, DOS_TIME)
                write_u16(out, DOS_DATE)
                write_u32(out, crc)
                write_u32(out, payload.len())
                write_u32(out, e.data.len())
                write_u16(out, name_bytes.len())
                write_u16(out, 0)
                write_bytes(out, name_bytes)
                write_bytes(out, payload)
                methods.set(i, method)
                crcs.set(i, crc)
                csizes.set(i, payload.len())
                usizes.set(i, e.data.len())
                i = i + 1

    Int: cd_start = out.len()
    Int: j = 0
    loop
        match j >= n
            true => break
            false =>
                ZipEntry: e2 = entries.get(j)
                Array(Byte): name_bytes2 = core.bytes.from_string(e2.name)
                write_u32(out, CENTRAL_HEADER_SIG)
                write_u16(out, 20)
                write_u16(out, 20)
                write_u16(out, 0)
                write_u16(out, methods.get(j))
                write_u16(out, DOS_TIME)
                write_u16(out, DOS_DATE)
                write_u32(out, crcs.get(j))
                write_u32(out, csizes.get(j))
                write_u32(out, usizes.get(j))
                write_u16(out, name_bytes2.len())
                write_u16(out, 0)
                write_u16(out, 0)
                write_u16(out, 0)
                write_u16(out, 0)
                write_u32(out, 0)
                write_u32(out, offsets.get(j))
                write_bytes(out, name_bytes2)
                j = j + 1

    Int: cd_size = out.len() - cd_start
    write_u32(out, EOCD_SIG)
    write_u16(out, 0)
    write_u16(out, 0)
    write_u16(out, n)
    write_u16(out, n)
    write_u32(out, cd_size)
    write_u32(out, cd_start)
    write_u16(out, 0)
    return out

# ── Read ──────────────────────────────────────────────────────────────

# Scans backward for the EOCD signature (standard technique — a real
# archive may carry a trailing comment of up to 65535 bytes between the
# central directory and end of file, so the record isn't necessarily at
# a fixed offset from the end).
fn find_eocd(buf: Array(Byte)) -> Int
    Int: n = buf.len()
    match n < 22
        true => return -1
        false => ()
    Int: min_pos = n - 65557
    match min_pos < 0
        true =>
            min_pos = 0
        false => ()
    Int: pos = n - 22
    loop
        match pos < min_pos
            true => return -1
            false =>
                match read_u32(buf, pos) == EOCD_SIG
                    true => return pos
                    false =>
                        pos = pos - 1
    return -1

public fn read_archive(buf: Array(Byte)) -> Result(Array(ZipEntry))
    Int: eocd_pos = find_eocd(buf)
    match eocd_pos < 0
        true => return Err(ZipReadError("end of central directory record not found"))
        false => ()
    Int: n_entries = read_u16(buf, eocd_pos + 10)
    Int: cd_offset = read_u32(buf, eocd_pos + 16)
    Array(ZipEntry): result = []
    Int: pos = cd_offset
    Int: k = 0
    loop
        match k >= n_entries
            true => break
            false =>
                match read_u32(buf, pos) == CENTRAL_HEADER_SIG
                    true => ()
                    false => return Err(ZipReadError("malformed central directory entry"))
                Int: method = read_u16(buf, pos + 10)
                Int: crc = read_u32(buf, pos + 16)
                Int: csize = read_u32(buf, pos + 20)
                Int: usize = read_u32(buf, pos + 24)
                Int: name_len = read_u16(buf, pos + 28)
                Int: extra_len = read_u16(buf, pos + 30)
                Int: comment_len = read_u16(buf, pos + 32)
                Int: local_offset = read_u32(buf, pos + 42)
                String: name = core.bytes.to_string(buf.copy(pos + 46, pos + 46 + name_len))
                match read_u32(buf, local_offset) == LOCAL_HEADER_SIG
                    true => ()
                    false => return Err(ZipReadError("malformed local file header for '" + name + "'"))
                Int: local_name_len = read_u16(buf, local_offset + 26)
                Int: local_extra_len = read_u16(buf, local_offset + 28)
                Int: data_start = local_offset + 30 + local_name_len + local_extra_len
                Array(Byte): payload = buf.copy(data_start, data_start + csize)
                Array(Byte): raw = payload
                match method == 8
                    true =>
                        Result(Array(Byte)): dr = core.deflate.inflate(payload)
                        match dr
                            Ok(d: Array(Byte)) =>
                                raw = d
                            Err(de: DeflateError) =>
                                return Err(ZipReadError("inflate failed for '" + name + "': " + de.message))
                    false =>
                        match method == 0
                            true => ()
                            false => return Err(ZipReadError("unsupported compression method " + (method as String) + " for '" + name + "'"))
                match raw.len() != usize
                    true => return Err(ZipReadError("size mismatch for '" + name + "'"))
                    false => ()
                Int: actual_crc = core.crc32.crc32(raw)
                match actual_crc != crc
                    true => return Err(ZipReadError("CRC-32 mismatch for '" + name + "'"))
                    false => ()
                result.append(ZipEntry(name, raw))
                pos = pos + 46 + name_len + extra_len + comment_len
                k = k + 1
    return Ok(result)
