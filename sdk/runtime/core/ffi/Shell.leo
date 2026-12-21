module runtime.core.ffi.Shell

# Raw C bindings for runtime/shell_ops.c.
# Use os.shell for the safe, ergonomic API.
public extern sync
    fn leo_shell_run(cmd: String, out_output: *String, out_exit_code: *Int) -> Bool
