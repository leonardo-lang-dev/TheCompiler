# examples/job_queue/jobs.leo — the job model and its (deterministic)
# simulated processing.
#
# Two distinct failure modes, matching docs/leonardo-spec.md's own rule
# for choosing between the two error mechanisms ("if an error is
# something the caller could reasonably want to handle -> Result; if it
# is a bug in the program -> exception"):
#   - transient failure (any job whose id is a multiple of 4, on its
#     first attempt only) -> Result(String, JobError), retried by the
#     worker.
#   - one hardcoded "poison" job id -> raise/exception, unrecoverable,
#     caught by the worker so it doesn't take down the whole run, but
#     never retried.
# Both are deterministic (id-based, not os.random) so a kill/resume test
# script can assert exact outcomes across restarts.
module examples.job_queue.jobs

public type Job(id: Int, payload: String)
public type JobError(message: String)

exception PoisonJob

const Int: POISON_JOB_ID = 13

public fn is_poison(job_id: Int) -> Bool
    return job_id == POISON_JOB_ID

public sync fn process_job(job: Job, attempt: Int) -> Result(String)
    match is_poison(job.id)
        true  =>
            raise PoisonJob("job " + (job.id as String) + " payload is malformed: " + job.payload)
        false => ()
    match (job.id % 4 == 0) and (attempt < 2)
        true  => return Err(JobError(message: "transient failure on job " + (job.id as String) + " (attempt " + (attempt as String) + ")"))
        false => return Ok("job " + (job.id as String) + " done: " + job.payload)
