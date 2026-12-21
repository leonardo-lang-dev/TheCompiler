# examples/job_queue/main.leo — job queue with retries + app-level
# checkpoint/fault recovery (task #4 of the "10 real programs" list; see
# checkpoint.leo's header comment for why runtime/checkpoint.c isn't
# used). Producer/consumer over a Stream(Job): this file pushes every
# NOT-YET-completed job onto a stream, a single `future fn` worker
# consumes it, retrying transient failures and skipping the one poison
# job. Kill the process (`kill -9`) at any point during a run and re-run
# it: already-completed jobs (durably recorded in the checkpoint file)
# are never reprocessed. See runtime/demo_job_queue.sh for the automated
# kill/resume verification.
#
#   leonardo-c run examples/job_queue/main.leo
#   JOB_QUEUE_NUM_JOBS=50 JOB_QUEUE_CHECKPOINT=/tmp/jq.txt leonardo-c run examples/job_queue/main.leo
module examples.job_queue.main

import examples.job_queue.jobs as jobs
import examples.job_queue.checkpoint as checkpoint
import examples.job_queue.worker as worker
import os.process
import io.console

fn num_jobs() -> Int
    match os.process.env("JOB_QUEUE_NUM_JOBS")
        None => return 20
        Some(v: String) =>
            match v as Int
                Ok(n: Int)       => return n
                Err(bad: String) => return 20

fn already_done(completed: Array(Int), id: Int) -> Bool
    Int: i = 0
    loop
        match i >= completed.len()
            true  => return false
            false => ()
        match completed.get(i) == id
            true  => return true
            false => ()
        i = i + 1
    return false

fn expected_completions(total: Int) -> Int
    Int: poison_count = 0
    Int: i = 1
    loop
        match i > total
            true => break
            false => ()
        match jobs.is_poison(i)
            true  =>
                poison_count = poison_count + 1
            false => ()
        i = i + 1
    return total - poison_count

public fn run() -> Int
    Int: total = num_jobs()
    Array(Int): completed_before = checkpoint.load_completed()
    io.console.println("=== job queue demo: " + (total as String) + " job(s) total, " + (completed_before.len() as String) + " already completed (checkpoint: " + checkpoint.checkpoint_path() + ") ===")

    stream job_stream(Job)
        Int: id = 1
        loop
            match id > total
                true => break
                false => ()
            match already_done(completed_before, id)
                true  => ()
                false => push Job(id: id, payload: "payload-" + (id as String))
            id = id + 1
        close

    Cursor(Job): jobs_cur = job_stream.subscribe()
    start stream job_stream

    Promise(()): w = worker.run_worker(jobs_cur)
    Result(()): w_result = w.await()

    Array(Int): completed_after = checkpoint.load_completed()
    Int: expected = expected_completions(total)
    io.console.println("=== job queue demo: " + (completed_after.len() as String) + "/" + (expected as String) + " expected job(s) completed (" + (total as String) + " total, poison jobs never complete by design) ===")

    match completed_after.len() >= expected
        true =>
            io.console.println("=== job queue demo: OK ===")
            return 0
        false =>
            io.console.eprintln("=== job queue demo: INCOMPLETE ===")
            return 1
