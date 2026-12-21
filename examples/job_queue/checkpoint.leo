# examples/job_queue/checkpoint.leo — durable "what's already done" state
# for the job queue demo, using APPLICATION-level persistence rather than
# runtime/checkpoint.c.
#
# Why not runtime/checkpoint.c: leo_checkpoint_save/restore are real and
# correctly implemented in isolation, but a full grep of runtime/*.c,
# compiler/src/*.rs and sdk/ shows they are called from NOWHERE — not
# wired into any I/O operation automatically (despite
# docs/leonardo-spec.md describing "automatic checkpoint after every I/O
# operation"), not invoked by the scheduler on node failure/restart, and
# cross-node replication is a literal commented-out TODO in the source.
# It is genuine, disconnected dead code today, not a partial/buggy
# mechanism — so this demo cannot honestly claim to exercise it. See
# docs/status.md for the full investigation. This module instead builds
# the same observable guarantee (kill the process mid-run, restart it,
# already-completed jobs are never reprocessed) out of a plain durable
# file, which is a legitimate real-world pattern in its own right.
#
# Format: one completed job id per line, appended (never rewritten) as
# each job finishes. `os.fs.open_append` maps to fopen(path, "a")
# (confirmed via runtime/file_ops.c) — real O_APPEND semantics, so
# concurrent workers each appending one short line never interleave or
# corrupt each other's writes without any app-level locking. A hard kill
# mid-write can at worst truncate the LAST line, which load_completed
# below tolerates by discarding any line that doesn't parse as an Int.
module examples.job_queue.checkpoint

import os.fs
import os.process
import core.strings
import core.bytes

public fn checkpoint_path() -> String
    match os.process.env("JOB_QUEUE_CHECKPOINT")
        Some(p: String) => return p
        None => return "/tmp/job_queue_checkpoint.txt"

public fn mark_completed(job_id: Int) -> ()
    match os.fs.open_append(checkpoint_path())
        Err(e) => ()
        Ok(f: File) =>
            f.write_bytes(core.bytes.from_string((job_id as String) + "\n"))
            f.close()
    return ()

public fn load_completed() -> Array(Int)
    String: path = checkpoint_path()
    Array(Int): result = []
    match os.fs.exists(path)
        false => return result
        true => ()
    match os.fs.open_read(path)
        Err(e) => return result
        Ok(f: File) =>
            Array(Byte): data = f.read_all()
            f.close()
            String: text = core.bytes.to_string(data)
            Array(String): raw_lines = core.strings.lines(text)
            Int: i = 0
            loop
                match i >= raw_lines.len()
                    true => break
                    false => ()
                String: line = core.strings.trim(raw_lines.get(i))
                match core.strings.is_empty(line)
                    true => ()
                    false =>
                        match line as Int
                            Ok(n: Int) =>
                                result = result + [n]
                            Err(bad: String) => ()
                i = i + 1
    return result
