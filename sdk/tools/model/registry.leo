# tools.model.registry — shared volume lock/ready protocol (tooling
# spec's model/registry.leo; deployment spec's "Bootstrap del modello").
# Real, not a stub: os.fs (sdk/os/fs.leo) already gives everything this
# needs — exists()/open_write()/delete() over the two marker files
# (`.model-lock`, `.model-ready`) the deployment spec's bootstrap
# sequence is built around.
#
# `acquire_lock` is check-then-create, not O_EXCL-atomic — os.fs has no
# exclusive-create primitive, so two pods racing at the exact same
# millisecond could both observe `.model-lock` absent and both proceed.
# Narrow window, but real; closing it needs an atomic create-if-absent
# added to runtime/file_ops.c, not something to fake here.
module tools.model.registry

import os.fs

fn lock_path(volume: String) -> String
    return volume + "/.model-lock"

fn ready_path(volume: String) -> String
    return volume + "/.model-ready"

public sync fn model_ready(volume: String) -> Bool
    return os.fs.exists(ready_path(volume))

public sync fn acquire_lock(volume: String) -> Bool
    match os.fs.exists(lock_path(volume))
        true => return false
        false =>
            match os.fs.open_write(lock_path(volume))
                Err(e: IOError) => return false
                Ok(f: File) =>
                    f.close()
                    return true

public sync fn release_lock(volume: String) -> ()
    os.fs.delete(lock_path(volume))
    return ()

public sync fn write_ready_marker(volume: String) -> Result(Bool)
    File: f = os.fs.open_write(ready_path(volume)) bail
    f.close()
    return Ok(true)
