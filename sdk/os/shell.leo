module os.shell

import runtime.core.ffi.Shell as Shell

type ShellResult(output: String, exit_code: Int)

public fn run(cmd: String) -> Option(ShellResult)
    String: out = ""
    Int: code = 0
    match Shell.leo_shell_run(cmd, &out, &code)
        true =>
            return Some(ShellResult(out, code))
        false =>
            return None
