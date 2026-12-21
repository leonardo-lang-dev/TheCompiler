module os.process

import runtime.core.ffi.Process as Process

public fn pid() -> Int
    return Process.leo_process_pid()

# The operating system the program is running on: "linux" or "windows".
# For what differs between them, such as which programs exist to start
# (/bin/sh and cmd.exe).
public fn os_name() -> String
    match Process.leo_process_os_kind()
        1 => return "windows"
        _ => return "linux"

public fn env(name: String) -> Option(String)
    String: v = ""
    match Process.leo_process_env(name, &v)
        true =>
            return Some(v)
        false =>
            return None

public fn exit(code: Int) -> ()
    return Process.leo_process_exit(code)

# ── Subprocess execution — argv-based, no shell ──────────────────────────
#
# Distinct from os.shell.run: that one goes through /bin/sh -c, so a
# caller building a command from variable parts (an image tag, a
# registry URL, a file path) has to worry about shell metacharacters —
# there's no escaping helper anywhere in this SDK to do it safely.
# ProcessBuilder never involves a shell at all: each .arg() call becomes
# one argv slot handed directly to execvp, so there is no string to
# parse and therefore no injection surface, regardless of what an
# argument contains (spaces, quotes, `;`, `$(...)`, all just literal
# bytes in that one argv slot).
type ProcessError(message: String)
type ProcessResult(output: String, exit_code: Int)

public interface ProcessBuilder
    Int: handle

    # Appends one argument. Returns () rather than chaining (Leonardo
    # interface methods have no implicit `self` to hand back) — call it
    # once per argument as a statement, same shape as building up an
    # Array with repeated .append() calls.
    public fn arg(a: String) -> ()
        Process.leo_process_spawn_arg(handle, a)
        return ()

    # Runs the accumulated command. timeout_ms <= 0 waits indefinitely;
    # a positive timeout kills the child (SIGKILL) if it hasn't exited by
    # then, reported the same way any abnormal termination is: exit_code
    # -1 in the returned ProcessResult (this is still Ok — a killed
    # process ran, it just didn't reach a normal exit; distinguish "did
    # it succeed" by checking exit_code, not by matching Err here). Err
    # is reserved for the command never running at all (empty argv, or
    # fork/pipe exhaustion on the host) — NOT for a nonzero exit code or
    # "command not found", which surfaces as Ok(ProcessResult(exit_code: 127)),
    # the same convention a real shell uses. Frees the underlying handle
    # either way — a ProcessBuilder runs at most once.
    public fn run(timeout_ms: Int) -> Result(ProcessResult)
        String: out = ""
        Int: code = 0
        match Process.leo_process_spawn_run(handle, timeout_ms, &out, &code)
            true =>
                Process.leo_process_spawn_free(handle)
                return Ok(ProcessResult(output: out, exit_code: code))
            false =>
                Process.leo_process_spawn_free(handle)
                return Err(ProcessError("failed to launch process (empty command, or the host is out of processes/file descriptors)"))

# Starts building a command whose argv[0] is `program` (resolved via the
# process's PATH, same as execvp/a shell would — NOT relative to the
# Leonardo package). Append the rest of the arguments with repeated
# .arg() calls, then call .run(timeout_ms).
public fn command(program: String) -> ProcessBuilder
    Int: h = Process.leo_process_spawn_new()
    ProcessBuilder: p = ProcessBuilder(h)
    p.arg(program)
    return p
