module os.fs

import runtime.core.ffi.FileSystem as FileSystem
import os.process

type IOError(message: String)

public interface File
    Int: handle
    String: path

    public sync fn read_bytes(n: Int) -> Array(Byte)
        return FileSystem.leo_file_read_bytes(handle, n)

    # Reads the whole rest of the file. `Array(T).concat` always allocates
    # and copies a fresh `current_len + chunk_len` array — correct for a
    # single call, but calling it once per 64 KiB chunk in a loop makes the
    # TOTAL work O(n²) in the file's size: found via
    # tests/sdk_oci_test.leo timing out under valgrind (a 175 MB file took
    # 88 real seconds just in this loop, dominated by `sys` time — the
    # classic repeated-realloc signature, not a hang, but a genuine
    # quadratic-blowup bug). `leo_fs_file_size` already exists (`os.fs.size`
    # uses it) and gives an exact byte count for a real, stat-able file, so
    # the common case reads it in exactly ONE call — `fread` (this
    # function's own C implementation, `leo_file_read_bytes`) already loops
    # internally on short reads, so one call correctly reads up to EOF
    # regardless of how many `read_bytes()` calls came before this one
    # (over-requesting past the current position just means `fread` stops
    # at EOF and reports however many bytes it actually got, same as
    # before). Falls back to the old chunked loop only when the size can't
    # be determined (a non-regular file `stat` fails on, e.g. a FIFO) —
    # that path is unchanged, and still fine at its own historical usage
    # sizes.
    public sync fn read_all() -> Array(Byte)
        Int: total = 0
        match FileSystem.leo_fs_file_size(path, &total)
            true =>
                match total > 0
                    true => return FileSystem.leo_file_read_bytes(handle, total)
                    false => ()
            false => ()
        Array(Byte): result = []
        loop
            Array(Byte): chunk = FileSystem.leo_file_read_bytes(handle, 65536)
            match chunk.len() == 0
                true =>
                    break
                false =>
                    result = result.concat(chunk)
        return result

    public sync fn write_bytes(data: Array(Byte)) -> Int
        return FileSystem.leo_file_write_bytes(handle, data)

    public sync fn close() -> Int
        return FileSystem.leo_file_close(handle)

fn open_mode(path: String, mode: Int) -> Result(File)
    Int: h = 0
    match FileSystem.leo_file_open(path, mode, &h)
        true =>
            return Ok(File(h, path))
        false =>
            return Err(IOError("cannot open '" + path + "'"))

public fn open_read(path: String) -> Result(File)
    return open_mode(path, 0)

public fn open_write(path: String) -> Result(File)
    return open_mode(path, 1)

public fn open_append(path: String) -> Result(File)
    return open_mode(path, 2)

public fn exists(path: String) -> Bool
    return FileSystem.leo_fs_exists(path)

public fn is_dir(path: String) -> Bool
    return FileSystem.leo_fs_is_dir(path)

public fn size(path: String) -> Option(Int)
    Int: n = 0
    match FileSystem.leo_fs_file_size(path, &n)
        true =>
            return Some(n)
        false =>
            return None

public fn delete(path: String) -> Bool
    return FileSystem.leo_fs_delete(path) == 0

public fn mkdir(path: String) -> Bool
    return FileSystem.leo_fs_mkdir(path) == 0

public fn rename(from: String, to: String) -> Bool
    return FileSystem.leo_fs_rename(from, to) == 0

public fn list_dir(path: String) -> Array(String)
    return FileSystem.leo_fs_list_dir(path)

# ── Directories, portably (Linux and Windows) ─────────────────────────────
# Paths may use '/' on both systems; on Windows '\\' works too.

# The directory for temporary files: TMPDIR (Unix), else TEMP or TMP
# (always set on Windows), else /tmp.
public fn temp_dir() -> String
    match non_empty_env("TMPDIR")
        Some(d: String) => return d
        None => ()
    match non_empty_env("TEMP")
        Some(d: String) => return d
        None => ()
    match non_empty_env("TMP")
        Some(d: String) => return d
        None => return "/tmp"

fn non_empty_env(name: String) -> Option(String)
    match os.process.env(name)
        Some(v: String) =>
            match v.len() > 0
                true => return Some(v)
                false => return None
        None => return None

sync fn is_separator(b: Int) -> Bool
    return b == 47 or b == 92

# Creates `path` and every missing directory above it, as `mkdir -p`.
# True if `path` is a directory afterwards.
public fn mkdir_all(path: String) -> Bool
    match is_dir(path)
        true => return true
        false => ()
    # The parent: everything before the last separator (trailing
    # separators skipped). "" or a drive ("C:") means there's none to make.
    Int: end = path.len()
    loop
        match end > 1 and is_separator(path.byte_at(end - 1))
            true =>
                end = end - 1
            false => break
    Int: i = end - 1
    loop
        match i < 0 or is_separator(path.byte_at(i))
            true => break
            false =>
                i = i - 1
    match i > 0
        true =>
            String: parent = path.substring(0, i)
            match parent.len() == 2 and parent.byte_at(1) == 58
                true => ()
                false => mkdir_all(parent)
        false => ()
    mkdir(path)
    return is_dir(path)

# Deletes `path`: a file, or a directory with everything in it, as
# `rm -rf`. True if nothing is left (also when there was nothing).
public fn remove_all(path: String) -> Bool
    match is_dir(path)
        false =>
            match exists(path)
                true => return delete(path)
                false => return true
        true =>
            Array(String): entries = list_dir(path)
            Int: i = 0
            Int: n = entries.len()
            Bool: ok = true
            loop
                match i >= n
                    true => break
                    false => ()
                match remove_all(path + "/" + entries.get(i))
                    true => ()
                    false =>
                        ok = false
                i = i + 1
            match delete(path)
                true => ()
                false =>
                    ok = false
            return ok
