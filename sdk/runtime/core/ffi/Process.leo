module runtime.core.ffi.Process

# Raw C bindings for runtime/process_ops.c.
# Use os.process for the safe, ergonomic API.
public extern sync
    fn leo_process_pid() -> Int
    fn leo_process_os_kind() -> Int
    fn leo_process_env(name: String, out_val: *String) -> Bool
    fn leo_process_exit(code: Int) -> ()
    fn leo_process_spawn_new() -> Int
    fn leo_process_spawn_arg(handle: Int, arg: String) -> ()
    fn leo_process_spawn_run(handle: Int, timeout_ms: Int, out_output: *String, out_exit_code: *Int) -> Bool
    fn leo_process_spawn_free(handle: Int) -> ()
