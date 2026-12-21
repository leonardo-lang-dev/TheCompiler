# core.tar — a USTAR archive writer, written in Leonardo.
#
# Building a tar archive is pure byte-layout arithmetic over data already
# in Leonardo's hands (fixed-width header fields, octal-ASCII numbers, a
# checksum) — nothing an FFI call could do that Leonardo itself can't,
# same reasoning as core.binary/crypto.encoding. Writer only: this SDK's
# only consumer (tools.deploy.oci, building a container image's own new
# layer) never needs to read an existing tar archive back apart — a
# pulled base image's layer blobs are opaque, content-addressed bytes
# that get re-uploaded byte-for-byte, never unpacked.
#
# Every entry is written as a plain regular file (typeflag '0') — no
# directories, symlinks, or devices, since a container image layer is
# just "these files at these paths."
module core.tar

import core.bytes

public type TarEntry(name: String, mode: Int, size: Int, data: Array(Byte))

const Int: BLOCK_SIZE = 512

# Renders `n` as `width - 1` zero-padded octal ASCII digits followed by a
# single NUL — the standard USTAR numeric field encoding (mode/uid/gid/
# size/mtime/devmajor/devminor).
sync fn to_octal_field(n: Int, width: Int) -> Array(Byte)
    Int: digits = width - 1
    Array(Int): rev = []
    Int: v = n
    Int: d = 0
    loop
        match d >= digits
            true => break
            false =>
                rev.append(v % 8)
                v = v / 8
                d = d + 1
    Array(Byte): out = []
    Int: k = digits - 1
    loop
        match k < 0
            true => break
            false =>
                out.append((48 + rev.get(k)) as Byte)
                k = k - 1
    out.append(0 as Byte)
    return out

# Writes `s`'s bytes into exactly `width` bytes, truncated if too long
# (tar header fields are fixed-width) and NUL-padded if shorter.
sync fn pad_ascii(s: String, width: Int) -> Array(Byte)
    Array(Byte): sb = core.bytes.from_string(s)
    Int: n = sb.len()
    Int: copy_n = n
    match copy_n > width
        true =>
            copy_n = width
        false => ()
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= copy_n
            true => break
            false =>
                out.append(sb.get(i))
                i = i + 1
    Int: pad = width - copy_n
    Int: j = 0
    loop
        match j >= pad
            true => break
            false =>
                out.append(0 as Byte)
                j = j + 1
    return out

# Builds one complete 512-byte USTAR header. The checksum field is first
# filled with ASCII spaces (the value POSIX requires it to hold while the
# sum itself is computed over the whole header), then patched in place
# once the real sum is known — see the offsets below, which match the
# USTAR layout exactly (name[100] mode[8] uid[8] gid[8] size[12] mtime[12]
# chksum[8] typeflag[1] linkname[100] magic[6] version[2] uname[32]
# gname[32] devmajor[8] devminor[8] prefix[155] pad[12] = 512).
fn build_header(ent: TarEntry) -> Array(Byte)
    Array(Byte): h = []
    h = h.concat(pad_ascii(ent.name, 100))
    h = h.concat(to_octal_field(ent.mode, 8))
    h = h.concat(to_octal_field(0, 8))
    h = h.concat(to_octal_field(0, 8))
    h = h.concat(to_octal_field(ent.size, 12))
    h = h.concat(to_octal_field(0, 12))
    Int: chksum_offset = h.len()
    Int: s = 0
    loop
        match s >= 8
            true => break
            false =>
                h.append(32 as Byte)
                s = s + 1
    h.append(48 as Byte)
    h = h.concat(pad_ascii("", 100))
    h = h.concat(core.bytes.from_string("ustar"))
    h.append(0 as Byte)
    h.append(48 as Byte)
    h.append(48 as Byte)
    h = h.concat(pad_ascii("", 32))
    h = h.concat(pad_ascii("", 32))
    h = h.concat(to_octal_field(0, 8))
    h = h.concat(to_octal_field(0, 8))
    h = h.concat(pad_ascii("", 155))
    Int: pad_n = BLOCK_SIZE - h.len()
    Int: p = 0
    loop
        match p >= pad_n
            true => break
            false =>
                h.append(0 as Byte)
                p = p + 1

    Int: sum = 0
    Int: q = 0
    loop
        match q >= BLOCK_SIZE
            true => break
            false =>
                sum = sum + (h.get(q) as Int)
                q = q + 1

    # 6 octal digits + NUL (to_octal_field width 7), then a trailing
    # space — the exact 8-byte chksum field contents POSIX specifies.
    Array(Byte): chk = to_octal_field(sum, 7)
    Int: c = 0
    loop
        match c >= 7
            true => break
            false =>
                h.set(chksum_offset + c, chk.get(c))
                c = c + 1
    h.set(chksum_offset + 7, 32 as Byte)
    return h

# Serializes `entries` as a complete USTAR archive: one 512-byte header +
# data (padded to a 512-byte boundary) per entry, followed by two 512-byte
# zero blocks marking the end of the archive.
public fn write(entries: Array(TarEntry)) -> Array(Byte)
    Array(Byte): out = []
    Int: i = 0
    loop
        match i >= entries.len()
            true => break
            false =>
                TarEntry: e = entries.get(i)
                out = out.concat(build_header(e))
                out = out.concat(e.data)
                Int: rem = e.data.len() % BLOCK_SIZE
                match rem == 0
                    true => ()
                    false =>
                        Int: pad = BLOCK_SIZE - rem
                        Int: p = 0
                        loop
                            match p >= pad
                                true => break
                                false =>
                                    out.append(0 as Byte)
                                    p = p + 1
                i = i + 1
    Int: j = 0
    loop
        match j >= (2 * BLOCK_SIZE)
            true => break
            false =>
                out.append(0 as Byte)
                j = j + 1
    return out
