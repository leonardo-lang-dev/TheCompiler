# examples/job_queue/worker.leo — the single consumer of the job stream.
#
# One worker (not several) consuming one `Cursor(Job)`: Leonardo's
# `Stream(T)` gives every subscriber an INDEPENDENT cursor that sees
# every push (confirmed via tests/sdk_stream_test.leo's two-cursor
# case — both cursors see the full 100+200 sequence) — it is a
# broadcast/fan-out primitive, not a load-balanced work queue. Multiple
# workers subscribing to the same stream would each reprocess every job,
# not divide the work, so a real partitioned multi-worker queue would
# need its own coordination layer on top — out of scope for this demo,
# whose point is retry + fault-recovery semantics, not work partitioning.
#
# Exception names are resolved by bare name only (a global FNV-1a hash,
# `codegen.rs`'s `exc_name_to_id` — confirmed by reading the codegen: a
# `catch` clause's dotted prefix, e.g. `core.math.InvalidArgument`, is
# parsed but only the LAST path segment is ever used to look up the
# exception id), so `catch PoisonJob(...)` below matches
# `examples.job_queue.jobs`'s `exception PoisonJob` with no import
# needed for the exception itself, same as `Job`/`JobError` (Leonardo
# type names resolve globally by bare name, not through the import
# alias — confirmed by examples/trading_sim/engine.leo using bare
# `Trade` from `book.leo` without a `book.` prefix).
module examples.job_queue.worker

import examples.job_queue.jobs as jobs
import examples.job_queue.checkpoint as checkpoint
import io.console
import os.process
import os.time

const Int: MAX_ATTEMPTS = 3

# Artificial per-job delay, off by default. `runtime/demo_job_queue.sh`
# sets this so a real `kill -9` mid-run has a real window to land in —
# without it every job here finishes in low-microseconds and there is no
# process to kill "mid-run" against.
fn delay_ms() -> Int
    match os.process.env("JOB_QUEUE_DELAY_MS")
        None => return 0
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return 0

fn process_with_retries(job: Job) -> ()
    match delay_ms() > 0
        true  => os.time.sleep_millis(delay_ms())
        false => ()
    Int: attempt = 1
    Bool: done = false
    loop
        match done
            true  => break
            false => ()
        match attempt > MAX_ATTEMPTS
            true =>
                io.console.println("[worker] job " + (job.id as String) + " gave up after " + (MAX_ATTEMPTS as String) + " attempts")
                done = true
            false =>
                # E019: every call inside a `try` block must be sync/local
                # (raise/catch is setjmp/longjmp-based, single-thread only —
                # a default-modifier call could run on another node, where
                # there'd be no valid try frame left to unwind into). So the
                # try body here is kept to exactly the one sync call that can
                # raise; every I/O call below (io.console.println,
                # checkpoint.mark_completed -- both plain default-modifier
                # SDK functions) happens AFTER the try/catch, driven by the
                # plain local booleans it set.
                Result(String): outcome = Ok("")
                Bool: poisoned = false
                String: poison_msg = ""
                try
                    outcome = jobs.process_job(job, attempt)
                catch PoisonJob(msg: String)
                    poisoned = true
                    poison_msg = msg
                match poisoned
                    true =>
                        io.console.println("[worker] job " + (job.id as String) + " POISONED, skipping permanently: " + poison_msg)
                        done = true
                    false =>
                        match outcome
                            Ok(msg: String) =>
                                io.console.println("[worker] " + msg)
                                checkpoint.mark_completed(job.id)
                                done = true
                            Err(e: JobError) =>
                                io.console.println("[worker] " + e.message + " -- retrying")
                                attempt = attempt + 1
    return ()

public future fn run_worker(jobs_cur: Cursor(Job)) -> ()
    loop
        match jobs_cur.read()
            None =>
                break
            Some(job: Job) =>
                process_with_retries(job)
    return ()
